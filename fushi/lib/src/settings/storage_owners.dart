/// 存储页各类数据的所有者（架构重构 D1，类型见 fushi_engine `storage/storage_usage.dart`）。
///
/// 每个所有者做两件事：枚举自己的条目（路径取自它写盘时用的同一套函数 / 库里记着的
/// 路径），以及给出每条的删除原语、标题和确认文案。删除一律是各域既有的删除链，由
/// `StorageUsageActions` 把真实原语接进来；这里没有任何裸 `Directory.delete`
/// （[deleteStorageDerivedFiles] 除外：它就是「删除 = 删路径」那类数据的原语）。
///
/// 新增一种可清理的数据：写一个所有者，加进 `StorageUsageActions.owners`。页面、
/// 控制通道、一键清缓存都不用改。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show Listenable;
import 'package:fushi_audio/fushi_audio.dart' show AudiobookStorage;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/asr/asr_job_tree.dart';
import 'package:fushi_engine/epub/epub_image_index_cache.dart'
    show
        EpubImageIndexClearResult,
        clearEpubImageIndexCache,
        measureEpubImageIndexCache;
import 'package:fushi_engine/foundation/engine_platform_hooks.dart'
    show evictImageCacheForFile, releaseImageCacheBeforeDelete;
import 'package:fushi_engine/media/video/library/auto_frame_cover_write.dart'
    show AutoFrameCoverReleaseResult;
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show CoverMeta, CoverOrigin, CoverOriginDisplay;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart'
    show kVideoSubtitleJobTree;
import 'package:fushi_engine/sync/interconnect_file_box_prune.dart'
    show InterconnectSyncDataUsage, measureInterconnectSyncData;
import 'package:fushi_engine/storage/path_containment.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/asr/music_asr_subtitle_sink.dart'
    show kMusicSubtitleJobTree;
import 'package:fushi/src/media/metadata/book_art_store.dart'
    show BookArtLayer, BookArtStore;
import 'package:fushi/src/media/video/video_shader_downloader.dart'
    show
        anime4kManifestFileNames,
        deleteAnime4kPresetFiles,
        isAnime4kPresetFile;
import 'package:fushi/src/mining/galgame_cover_lock.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/storage_usage_service.dart';
import 'package:fushi/src/sync/backup_archive_name.dart'
    show isBackupArchiveName;

/// 「删除 = 删路径」的原语：这些路径没有任何 DB 行引用，裸删不绕过墓碑 / 引用护栏。
/// 已经不在磁盘上 = 目标状态已达成，按成功处理。返回 null = 成功。
Future<String?> deleteStorageDerivedFiles(List<String> paths) async {
  for (final String path in paths) {
    try {
      final FileSystemEntityType type = await FileSystemEntity.type(path);
      switch (type) {
        case FileSystemEntityType.directory:
          await Directory(path).delete(recursive: true);
        case FileSystemEntityType.notFound:
          break;
        default:
          await File(path).delete();
      }
    } on FileSystemException catch (e) {
      return '${p.basename(path)}: $e';
    }
  }
  return null;
}

/// 一个会变的条件：此刻成不成立，连同它的变化通知。两者成对必填，缺一个编不过
/// （所有者据它给 [StorageEntryBlock]：有判据就有通知）。
class ObservedCondition {
  const ObservedCondition({required this.isActive, required this.changes});

  /// 条件此刻是否成立。
  final bool Function() isActive;

  /// [isActive] 的答案可能变化时通知。
  final Listenable changes;
}

/// [listenable] 的通知转成事件流（所有者的 [StorageEntryBlock.changes] 用：引擎层的所有者接口不
/// 依赖 Flutter）。有人听才挂监听，没人听就摘掉。
Stream<void> listenableChanges(Listenable listenable) =>
    notifierChanges(listenable.addListener, listenable.removeListener);

/// 任何「加 / 摘监听器」形状的通知源（Flutter `Listenable`、引擎的
/// `EngineChangeNotifier`）转成事件流：有人听才挂监听，没人听就摘掉。
Stream<void> notifierChanges(
  void Function(void Function() listener) addListener,
  void Function(void Function() listener) removeListener,
) {
  late final StreamController<void> controller;
  void notify() => controller.add(null);
  controller = StreamController<void>.broadcast(
    onListen: () => addListener(notify),
    onCancel: () => removeListener(notify),
  );
  return controller.stream;
}

/// 几个事件流合成一个：有人听才订阅它们，没人听就全部取消。
Stream<void> mergedChanges(List<Stream<void>> sources) {
  final List<StreamSubscription<void>> subscriptions =
      <StreamSubscription<void>>[];
  late final StreamController<void> controller;
  controller = StreamController<void>.broadcast(
    onListen: () {
      for (final Stream<void> source in sources) {
        subscriptions.add(source.listen(controller.add));
      }
    },
    onCancel: () async {
      final List<StreamSubscription<void>> all = List.of(subscriptions);
      subscriptions.clear();
      for (final StreamSubscription<void> s in all) {
        await s.cancel();
      }
    },
  );
  return controller.stream;
}

// ── 专属临时根下的进程会话 ──────────────────────────────────────────────────

/// 一个进程会话的占用（可跨 isolate 发送）。
typedef _ScratchSessionUsage = ({
  String name,
  String directory,
  List<String> paths,
  bool inUse,
  int bytes,
});

/// 在顶层函数里造闭包：发给后台 isolate 的东西只有这个路径。
List<_ScratchSessionUsage> Function() _scratchSessionsJob(
  final String scratchRoot,
) =>
    () => <_ScratchSessionUsage>[
      for (final ScratchSession s in scratchSessionsSync(
        Directory(scratchRoot),
      ))
        (
          name: s.name,
          directory: s.directory,
          paths: s.paths,
          inUse: s.inUse,
          bytes: treeBytesSync(s.directory),
        ),
    ];

/// 回收 [name] 这一个会话（持着它的会话目录锁判死、删）；返回失败原因，null = 已经不在盘上了。
String? Function() _reclaimScratchSessionJob(
  final String scratchRoot,
  final String name,
  final String directory,
) => () {
  final List<String> failures = <String>[];
  reclaimDeadScratchSessionsSync(
    Directory(scratchRoot),
    failures: failures,
    only: <String>{name},
  );
  if (failures.isNotEmpty) return failures.join('\n');
  return Directory(directory).existsSync() ? 'session $name is in use' : null;
};

/// 专属临时根下的进程会话（D5，fushi_core `scratch_root.dart`）的所有者：每个进程的
/// 在途文件各在自己的会话目录里。
///
/// - 进程还活着的会话（本进程的；别的 Fushi 进程的会话目录还被锁着）只读：里面是进行中的
///   导出 / 同步 / 解包暂存，删了就是把别人做到一半的活弄坏；
/// - 会话目录没人锁着的会话是残留，可以删——删的时候重新试一次锁（报告与删除之间判定可能
///   变了，例如报告时那个进程正在认领）。启动清扫本来就会回收它们，这里是让用户在清扫
///   之前也看得到、清得掉。
///
/// 不进一键清缓存（[deletesPlainFiles] 为 false）：那条路径是裸删路径，不看锁。
///
/// 会话在哪个根下只看这一轮扫描的缓存根（[StorageScanContext.cacheChildren] 里名为
/// `fushi_sessions` 的目录），不另外去问 fushi_core 的专属临时根：宿主报告的根是唯一
/// 判据，换了根（测试注入的根、无头服务端的根）就不会把别处的会话算进来。
class ScratchSessionsOwner extends StorageAreaOwner with StorageEntryOwner {
  const ScratchSessionsOwner({this.run = runIsolateWithRoots});

  final StorageIsolateRunner run;

  /// 线上 `kind` 名（控制通道 ls，冻结）。
  static const String kWireKind = 'scratchSession';

  @override
  StorageCategoryId get category => StorageCategoryId.cache;

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    final List<String> roots = <String>[
      for (final StorageChild child in await context.cacheChildren())
        if (!child.isFile &&
            p.basename(child.path) == kScratchSessionsDirectoryName)
          p.dirname(child.path),
    ];
    final List<_ScratchSessionUsage> sessions = <_ScratchSessionUsage>[
      for (final String root in roots)
        ...await context.computedUnder<List<_ScratchSessionUsage>>(
          scratchSessionsRootPath(root),
          _scratchSessionsJob(root),
        ),
    ];
    return <StorageClaim>[
      for (final _ScratchSessionUsage s in sessions)
        StorageClaim(
          id: s.directory,
          label: '$kScratchSessionsDirectoryName/${s.name}',
          owner: this,
          paths: s.paths,
          bytes: s.bytes,
          deletability: s.inUse
              ? StorageEntryDeletability.no
              : StorageEntryDeletability.confirm,
        ),
    ];
  }

  @override
  String wireKindOf(StorageEntryUsage entry) => kWireKind;

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) =>
      StorageDeletePrompt(body: t.storage_entry_delete_files_confirm_body);

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async =>
      StorageEntryDeleteOutcome.of(
        await run(
          _reclaimScratchSessionJob(
            // 条目 id 就是会话目录 `<根>/fushi_sessions/<名字>`。
            p.dirname(p.dirname(entry.id)),
            p.basename(entry.id),
            entry.id,
          ),
        ),
      );
}

/// 没有专门所有者的磁盘子项（登记区域根下的文件、缓存 / 临时根里的东西）。删除就是
/// 删路径；能不能删由区域 / 根的登记决定（扫描器从登记表取），这里只执行。
class StorageFilesOwner extends StorageEntryOwner {
  const StorageFilesOwner({this.deleteFiles = deleteStorageDerivedFiles});

  final Future<String?> Function(List<String> paths) deleteFiles;

  /// 线上 `kind` 名（控制通道 ls，冻结）：只读子项 / 可直接删的派生文件。
  static const String kReadOnlyWireKind = 'readOnly';
  static const String kDeletableWireKind = 'derivedFile';

  @override
  bool get deletesPlainFiles => true;

  @override
  String wireKindOf(StorageEntryUsage entry) =>
      entry.deletable ? kDeletableWireKind : kReadOnlyWireKind;

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) =>
      StorageDeletePrompt(body: t.storage_entry_delete_files_confirm_body);

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async =>
      StorageEntryDeleteOutcome.of(await deleteFiles(entry.paths));
}

// ── 书（EPUB / 漫画 / 纯字幕书）─────────────────────────────────────────────

/// 一本书的库内信息（由 `loadStorageBookRefs` 从 `epub_books` + `srt_books` +
/// `audiobooks` 三张表取出）。
class StorageBookRef {
  const StorageBookRef({
    required this.id,
    required this.title,
    required this.extractDir,
    this.ledgerOwners = const <ManagedFileOwner>{},
    this.audioPaths = const <String>[],
    this.standaloneSubtitleBook = false,
  });

  /// 域内主键：EPUB 书是 `EpubBooks.bookKey`，[standaloneSubtitleBook] 时是
  /// `SrtBooks.uid`（standalone 字幕书的 bookKey 恒空串，做不了身份）。
  final String id;

  final String title;

  /// `EpubBooks.extractDir`（解压正文绝对路径；这是唯一真相，**不要**用
  /// bookKey 重新派生——pre-v16 的书目录名是旧 int id）。standalone 字幕书没有
  /// EPUB 正文载体，传空串。
  final String extractDir;

  /// 这本书在受管文件账本里的属主（BUG-5818）：正文行、配对的有声书行与字幕书行，以及
  /// 它们按书键派生的持久目录（`audiobook_persist_dir` / `srt_book_persist_dir`）。这本书
  /// 占的受管文件 = 账本里这些属主引用的条目（[StorageLedgerView.byOwner]），不再按书键
  /// 哈希自己派生持久目录。
  final Set<ManagedFileOwner> ledgerOwners;

  /// 库里记的音频真实路径（`AudiobookStorage.recordedAudioPaths`）：受管区域之外的引用
  /// 导入原件只读展示（受管区域里的已是账本条目）。
  final List<String> audioPaths;

  /// 纯字幕书 / standalone 有声书：没有 EpubBooks 行，删除走 `SrtBookRepository.delete`
  /// 而不是 `ReaderFushiSource.deleteBook`（那条路按 bookKey 找行，必然落空）。
  final bool standaloneSubtitleBook;
}

class _BookEntryOwner extends StorageEntryOwner {
  const _BookEntryOwner(this.wireKind, this.deleteById);

  final String wireKind;

  /// 返回 null = 成功，非 null = 失败原因。
  final Future<String?> Function(String id) deleteById;

  @override
  String wireKindOf(StorageEntryUsage entry) => wireKind;

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) =>
      StorageDeletePrompt(body: t.storage_entry_delete_book_confirm_body);

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async =>
      StorageEntryDeleteOutcome.of(await deleteById(entry.id));
}

/// 书库（`fushi_books` + `audiobooks`）的所有者。一本书占的路径 = 解压正文 + 账本里
/// 这本书的属主引用的受管文件（解压目录、有声书持久目录、明文音频…，字节取账本记的，
/// BUG-5818）+ 库里记着的音频路径。
class BookStorageOwner extends StorageAreaOwner {
  BookStorageOwner({
    required this.books,
    required Future<String?> Function(String bookKey) deleteBook,
    required Future<String?> Function(String uid) deleteSrtBook,
  }) : _epub = _BookEntryOwner(kEpubWireKind, deleteBook),
       _subtitle = _BookEntryOwner(kSubtitleBookWireKind, deleteSrtBook);

  static const String kEpubWireKind = 'book';
  static const String kSubtitleBookWireKind = 'srtBook';

  final Future<List<StorageBookRef>> Function() books;
  final StorageEntryOwner _epub;
  final StorageEntryOwner _subtitle;

  @override
  StorageCategoryId get category => StorageCategoryId.books;

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    final StorageLedgerView? ledger = context.ledger;
    return <StorageClaim>[
      for (final StorageBookRef book in await books())
        StorageClaim(
          id: book.id,
          label: book.title,
          owner: book.standaloneSubtitleBook ? _subtitle : _epub,
          paths: <String>{
            if (book.extractDir.isNotEmpty) book.extractDir,
            if (ledger != null)
              for (final ManagedFileOwner owner in book.ledgerOwners)
                for (final StorageLedgerEntry e
                    in ledger.byOwner[owner] ?? const <StorageLedgerEntry>[])
                  e.path,
          }.toList(),
          referencedPaths: book.audioPaths,
        ),
    ];
  }
}

/// 存储页书籍条目的库内信息：`epub_books` + `srt_books` + `audiobooks` 三张表。
///
/// `epub_books` 只读瘦投影（[FushiDatabase.getEpubBookMetas]）：整行里每本几十 KB
/// 的 `chaptersJson` / `tocJson` 这里用不上，几百本书整行读就是几十 MB 字符串经
/// drift 后台 isolate 拷回 UI isolate 解码——开存储页卡顿的根因
/// （settings-storage-page-open-jank）。
Future<List<StorageBookRef>> loadStorageBookRefs(FushiDatabase db) async {
  final List<EpubBookMeta> rows = await db.getEpubBookMetas();
  final List<SrtBookRow> srtRows = await db.getAllSrtBooks();
  final List<AudiobookRow> audiobookRows = await db.getAllAudiobooks();
  final Map<String, List<String>> audioPathsByBookKey =
      <String, List<String>>{};
  for (final AudiobookRow ab in audiobookRows) {
    if (ab.bookKey.isEmpty) continue;
    (audioPathsByBookKey[ab.bookKey] ??= <String>[]).addAll(
      AudiobookStorage.recordedAudioPaths(
        audioRoot: ab.audioRoot,
        audioPaths: ab.audioPathsJson,
      ),
    );
  }
  final Map<String, Set<ManagedFileOwner>> ownersByBookKey =
      <String, Set<ManagedFileOwner>>{};
  for (final AudiobookRow ab in audiobookRows) {
    if (ab.bookKey.isEmpty) continue;
    (ownersByBookKey[ab.bookKey] ??= <ManagedFileOwner>{}).addAll(
      _audiobookOwners(ab),
    );
  }
  final List<SrtBookRow> standaloneSrtRows = <SrtBookRow>[];
  for (final SrtBookRow srt in srtRows) {
    if (srt.bookKey.isEmpty) {
      standaloneSrtRows.add(srt);
      continue;
    }
    (ownersByBookKey[srt.bookKey] ??= <ManagedFileOwner>{}).addAll(
      _srtBookOwners(srt),
    );
    (audioPathsByBookKey[srt.bookKey] ??= <String>[]).addAll(
      AudiobookStorage.recordedAudioPaths(
        audioRoot: srt.audioRoot,
        audioPaths: srt.audioPathsJson,
      ),
    );
  }
  return <StorageBookRef>[
    for (final EpubBookMeta row in rows)
      StorageBookRef(
        id: row.bookKey,
        title: row.title,
        extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
        ledgerOwners: <ManagedFileOwner>{
          (kind: ManagedFileOwnerKind.epubBook, id: row.bookKey),
          ...ownersByBookKey[row.bookKey] ?? const <ManagedFileOwner>{},
        },
        audioPaths: audioPathsByBookKey[row.bookKey] ?? const <String>[],
      ),
    for (final SrtBookRow srt in standaloneSrtRows)
      StorageBookRef(
        id: srt.uid,
        title: srt.title,
        // 无 EPUB 正文载体：磁盘占用全在 persist 目录 / audioRoot 里。
        extractDir: '',
        ledgerOwners: _srtBookOwners(srt),
        audioPaths: AudiobookStorage.recordedAudioPaths(
          audioRoot: srt.audioRoot,
          audioPaths: srt.audioPathsJson,
        ),
        standaloneSubtitleBook: true,
      ),
  ];
}

// 属主在账本里的身份是主键的文本形态（`ManagedFileOwnerKind.ownerIdSql`）：`epub_books`
// 是 `book_key`，`audiobooks` / `srt_books` 是整数 `id`。

Set<ManagedFileOwner> _audiobookOwners(AudiobookRow row) => <ManagedFileOwner>{
  (kind: ManagedFileOwnerKind.audiobook, id: '${row.id}'),
  (kind: ManagedFileOwnerKind.audiobookPersistDir, id: '${row.id}'),
};

Set<ManagedFileOwner> _srtBookOwners(SrtBookRow row) => <ManagedFileOwner>{
  (kind: ManagedFileOwnerKind.srtBook, id: '${row.id}'),
  (kind: ManagedFileOwnerKind.srtBookPersistDir, id: '${row.id}'),
};

// ── 词典 ────────────────────────────────────────────────────────────────────

/// 词典资源（`dictionaryResources/<词典名>`）的所有者。
class DictionaryStorageOwner extends StorageAreaOwner with StorageEntryOwner {
  const DictionaryStorageOwner({
    required this.names,
    required this.deleteDictionary,
    this.displayNames,
  });

  static const String kWireKind = 'dictionary';

  /// 词典真名清单（真名就是磁盘目录名，也是删除路由主键）。
  final Future<List<String>> Function() names;

  /// 词典改名（v95）：真名 -> 显示名，只含改过名的。只翻译给人看的 label。
  final Future<Map<String, String>> Function()? displayNames;

  /// 返回 null = 成功，非 null = 失败原因。
  final Future<String?> Function(String name) deleteDictionary;

  @override
  StorageCategoryId get category => StorageCategoryId.dictionaries;

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    final String root = EngineStorageArea.dictionaryResources.pathUnder(
      context.documents.path,
    );
    final Map<String, String> display =
        await displayNames?.call() ?? const <String, String>{};
    return <StorageClaim>[
      for (final String name in await names())
        StorageClaim(
          id: name,
          label: display[name] ?? name,
          owner: this,
          paths: <String>[p.join(root, name)],
        ),
    ];
  }

  @override
  String wireKindOf(StorageEntryUsage entry) => kWireKind;

  @override
  String titleOf(StorageEntryUsage entry) => entry.label;

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) =>
      StorageDeletePrompt(body: t.storage_entry_delete_dictionary_confirm_body);

  @override
  bool get deletesPlainFiles => false;

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async =>
      StorageEntryDeleteOutcome.of(await deleteDictionary(entry.id));
}

// ── 视频 ────────────────────────────────────────────────────────────────────

/// 一条视频库行（由 `loadStorageVideoRefs` 从 `video_books` + 合集成员表取出）。
class StorageVideoRef {
  const StorageVideoRef({
    required this.id,
    required this.title,
    required this.videoPath,
    this.group,
  });

  /// `VideoBooks.bookUid`。
  final String id;

  final String title;

  /// `VideoBooks.videoPath`（本地文件绝对路径；网络行 / 外部路径不在受管根内，
  /// 不成明细）。
  final String videoPath;

  /// 所属作品（视频合集）名；不在任何合集里 = null。
  final String? group;
}

/// 视频库的所有者：文件落在「视频下载」类目受管根之内的库行逐条成明细，删除走视频
/// 库自己的删除链（放播放器句柄 → 联动下载任务 → 删行 → 删文件）。
class VideoStorageOwner extends StorageAreaOwner with StorageEntryOwner {
  const VideoStorageOwner({required this.videos, required this.deleteVideo});

  static const String kWireKind = 'videoBook';

  final Future<List<StorageVideoRef>> Function() videos;

  /// 删一条视频（行 + 文件）；返回 null = 成功。null = 删除链没接上，明细只读。
  final Future<String?> Function(String bookUid)? deleteVideo;

  @override
  StorageCategoryId get category => StorageCategoryId.videoDownloads;

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async =>
      <StorageClaim>[
        for (final StorageVideoRef video in await videos())
          StorageClaim(
            id: video.id,
            label: video.title,
            owner: this,
            referencedPaths: <String>[video.videoPath],
            group: video.group,
            deletability: deleteVideo == null
                ? StorageEntryDeletability.no
                : StorageEntryDeletability.confirm,
          ),
      ];

  @override
  String wireKindOf(StorageEntryUsage entry) => kWireKind;

  @override
  String titleOf(StorageEntryUsage entry) => entry.label;

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) =>
      StorageDeletePrompt(body: t.storage_entry_delete_video_confirm_body);

  @override
  bool get deletesPlainFiles => false;

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async {
    final Future<String?> Function(String bookUid)? delete = deleteVideo;
    if (delete == null) throw StateError('video delete not wired');
    return StorageEntryDeleteOutcome.of(await delete(entry.id));
  }
}

/// 存储页视频条目的库内信息：`video_books` 全部行 + 所属作品（视频合集）名。
///
/// 一条视频可属于多个合集：取 id 最小的那个（最早建立的，一般就是下载 / 导入时
/// 自动建的作品合集），保证每条视频只出现在一个组里。归组在 SQL 侧做完
/// （[FushiDatabase.videoBookPrimaryCollectionNames]）：整表读合集成员到 UI isolate
/// 再内存过滤，用户库是 85k 行只为用上几百行（BUG-5536）。
Future<List<StorageVideoRef>> loadStorageVideoRefs(FushiDatabase db) async {
  // 瘦投影（同 [loadStorageBookRefs]）：只取 uid / 标题 / 路径三列。
  final List<({String bookUid, String title, String videoPath})> rows = await db
      .allVideoBookPaths();
  final Map<String, String> groupOf = await db
      .videoBookPrimaryCollectionNames();
  return <StorageVideoRef>[
    for (final (:String bookUid, :String title, :String videoPath) in rows)
      StorageVideoRef(
        id: bookUid,
        title: title,
        videoPath: videoPath,
        group: groupOf[bookUid],
      ),
  ];
}

// ── 主库快照残留 ────────────────────────────────────────────────────────────

/// support 根下主库快照残留（`fushi.db.corrupt-bak-<stamp>.db*`、旧
/// `hibiki.db.bak.v16.*` 等，BUG-1870）的所有者：聚成**一条**。识别口径直接用
/// fushi_core 的 [isDeletableDatabaseSnapshot]（形态白名单 + 恢复流程所有权门控），
/// 与删除原语 `deleteDatabaseSnapshotFiles` 同源：展示什么就删什么。
class DatabaseSnapshotsOwner extends StorageAreaOwner with StorageEntryOwner {
  const DatabaseSnapshotsOwner({required this.deleteSnapshots});

  static const String kWireKind = 'databaseSnapshots';

  /// 聚合条目的域内主键（UI 用它做忙碌态 / 去重）。
  static const String kEntryId = 'database-snapshots';

  final Future<DatabaseSnapshotDeletionResult> Function() deleteSnapshots;

  @override
  StorageCategoryId get category => StorageCategoryId.database;

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    // 所有权门控需要「同目录还有哪些文件」：用扫描器已经列好的那份清单，不二次 IO。
    final List<StorageChild> children = await context.childrenOf(
      context.support.path,
    );
    final Set<String> names = <String>{
      for (final StorageChild child in children) p.basename(child.path),
    };
    final List<StorageChild> snapshots = <StorageChild>[
      for (final StorageChild child in children)
        if (child.isFile &&
            isDeletableDatabaseSnapshot(p.basename(child.path), names))
          child,
    ];
    if (snapshots.isEmpty) return const <StorageClaim>[];
    final List<String> paths = <String>[
      for (final StorageChild child in snapshots) child.path,
    ];
    return <StorageClaim>[
      StorageClaim(
        id: kEntryId,
        label: '${p.basename(context.support.path)}/${_stemLabel(paths)}.*',
        owner: this,
        paths: paths,
        bytes: snapshots.fold<int>(
          0,
          (int sum, StorageChild child) => sum + child.bytes,
        ),
      ),
    ];
  }

  /// 兜底 label 里的库名部分，按**实际命中的**主库名生成：老用户盘上几十个文件全是
  /// `hibiki.db.*`，写死 `fushi.db.*` 一个都描述不到（BUG-1870 审查）。
  static String _stemLabel(List<String> snapshotPaths) {
    final List<String> stems = <String>{
      for (final String path in snapshotPaths)
        if (databaseSnapshotMainFileName(p.basename(path)) case final String s)
          s,
    }.toList()..sort();
    return stems.length == 1 ? stems.single : '{${stems.join(',')}}';
  }

  @override
  String wireKindOf(StorageEntryUsage entry) => kWireKind;

  @override
  String titleOf(StorageEntryUsage entry) =>
      t.storage_entry_database_snapshots_label(n: entry.paths.length);

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) => StorageDeletePrompt(
    body: t.storage_entry_delete_database_snapshots_confirm_body,
  );

  @override
  bool get deletesPlainFiles => false;

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async {
    // 逐文件容错：部分文件被占用时其余照删，磁盘变了就要重扫。
    final DatabaseSnapshotDeletionResult result = await deleteSnapshots();
    return StorageEntryDeleteOutcome(
      failure: storageSnapshotDeleteFailureReason(result),
      changed: result.deleted.isNotEmpty,
    );
  }
}

/// 快照批量删除的失败摘要：全成功 → null；否则「第一个失败的文件名: 原因
/// (+还有几个)」。
String? storageSnapshotDeleteFailureReason(
  DatabaseSnapshotDeletionResult result,
) {
  if (!result.hasFailures) return null;
  final MapEntry<String, String> first = result.failures.entries.first;
  final int rest = result.failures.length - 1;
  final String head = '${p.basename(first.key)}: ${first.value}';
  return rest > 0 ? '$head (+$rest)' : head;
}

// ── 备份包 ──────────────────────────────────────────────────────────────────

/// 缓存 / 临时根里上一次导出遗留的本地备份归档的所有者：聚成一条，逐条确认后删
/// （用户数据，不进一键清缓存）。
class BackupArchivesOwner extends StorageAreaOwner with StorageEntryOwner {
  const BackupArchivesOwner({this.deleteFiles = deleteStorageDerivedFiles});

  static const String kWireKind = 'backupArchives';
  static const String kEntryId = 'backup-archives';

  final Future<String?> Function(List<String> paths) deleteFiles;

  @override
  StorageCategoryId get category => StorageCategoryId.backups;

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    final List<StorageChild> archives = <StorageChild>[
      for (final StorageChild child in await context.cacheChildren())
        if (child.isFile && isBackupArchiveName(p.basename(child.path))) child,
    ];
    if (archives.isEmpty) return const <StorageClaim>[];
    final List<String> paths = <String>[
      for (final StorageChild child in archives) child.path,
    ];
    return <StorageClaim>[
      StorageClaim(
        id: kEntryId,
        // 路径形状的身份串兜底，不是 UI 文案（显示名见 [titleOf]）。
        label:
            '${p.basename(p.dirname(paths.first))}/'
            '${p.basename(paths.first)}'
            '${paths.length > 1 ? ' +${paths.length - 1}' : ''}',
        owner: this,
        paths: paths,
        bytes: archives.fold<int>(
          0,
          (int sum, StorageChild child) => sum + child.bytes,
        ),
      ),
    ];
  }

  @override
  String wireKindOf(StorageEntryUsage entry) => kWireKind;

  @override
  String titleOf(StorageEntryUsage entry) =>
      t.storage_entry_backups_label(n: entry.paths.length);

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) =>
      StorageDeletePrompt(body: t.storage_entry_delete_backups_confirm_body);

  @override
  bool get deletesPlainFiles => false;

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async =>
      StorageEntryDeleteOutcome.of(await deleteFiles(entry.paths));
}

// ── 互联同步数据 ────────────────────────────────────────────────────────────

/// 互联 host 同步数据（`<support>/sync-data`）的所有者：按用途拆成几条（BUG-4991）。
///
/// - 互联客户端共享数据、复习同步：只读，只要目录在就显示（0 也是信息）；
/// - 旧版残留：可清理（fushi_engine `pruneDeadInterconnectFileBox`，识别口径与
///   [measureInterconnectSyncData] 同源），为 0 不出现；host 运行中不让清——在跑的旧版本
///   客户端可能正往这些书文件夹里写（用户 2026-11-21 拍板）；
/// - 其余认不出的东西：只读，为 0 不出现。
///
/// 几条之和 = `<sync-data>` 整树，类目总量不因拆分少算。
class InterconnectSyncDataOwner extends StorageAreaOwner
    with StorageEntryOwner {
  const InterconnectSyncDataOwner({
    required this.prune,
    this.measure = _measureInIsolate,
    this.hostRunning,
  });

  static const String kLegacyWireKind = 'interconnectLegacyFileBox';

  /// 各条目的域内主键。
  static const String kSharedEntryId = 'interconnect-shared';
  static const String kSrsEntryId = 'interconnect-srs';
  static const String kLegacyEntryId = 'interconnect-legacy';
  static const String kOtherEntryId = 'interconnect-other';

  /// 清掉「旧版残留」书文件夹（参数是 `<sync-data>` 目录）。单个目录删不掉只记日志、
  /// 不抛，返回删掉的目录名。
  final Future<List<String>> Function(String syncDataDir) prune;

  /// 同步数据按用途归类（默认在后台 isolate 跑；它是 async IO，不走扫描器的同步
  /// 执行环境。widget 测试的 FakeAsync 区里真 isolate / 异步 IO 都不完成，注假实现）。
  final Future<InterconnectSyncDataUsage> Function(String syncDataDir) measure;

  /// 互联 host 此刻是否在运行，连同起停通知（真实现读 / 听
  /// `FushiSyncServerController`）。null = 没有 host，视为没在运行。
  final ObservedCondition? hostRunning;

  static Future<InterconnectSyncDataUsage> _measureInIsolate(
    String syncDataDir,
  ) => runIsolateWithRoots(() => measureInterconnectSyncData(syncDataDir));

  @override
  StorageCategoryId get category => StorageCategoryId.database;

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    const StorageArea area = EngineStorageArea.interconnectSyncData;
    final String syncDataDir = area.pathUnder(context.support.path);
    final bool exists = (await context.childrenOf(
      context.support.path,
    )).any((StorageChild child) => p.equals(child.path, syncDataDir));
    if (!exists) return const <StorageClaim>[];
    // 按用途拆分要把整棵同步数据树走一遍：结果按区域记进占用快照，区域没被失效就不重量。
    final InterconnectSyncDataUsage usage = await context.measuredUnder(
      syncDataDir,
      () => measure(syncDataDir),
    );
    final String base =
        '${p.basename(context.support.path)}/${area.relativePath}';
    StorageClaim claim(
      String id,
      String suffix,
      int bytes, {
      StorageEntryDeletability deletability = StorageEntryDeletability.no,
      int itemCount = 0,
    }) => StorageClaim(
      id: id,
      // 路径形状的身份串兜底，显示名见 [titleOf]。
      label: '$base ($suffix)',
      owner: this,
      paths: <String>[syncDataDir],
      bytes: bytes,
      deletability: deletability,
      itemCount: itemCount,
    );
    return <StorageClaim>[
      claim(kSharedEntryId, 'shared', usage.sharedBytes),
      claim(kSrsEntryId, 'srs', usage.srsBytes),
      if (usage.deadFileBoxBytes > 0 || usage.deadFileBoxFolders > 0)
        claim(
          kLegacyEntryId,
          'legacy',
          usage.deadFileBoxBytes,
          deletability: StorageEntryDeletability.confirm,
          itemCount: usage.deadFileBoxFolders,
        ),
      if (usage.otherBytes > 0) claim(kOtherEntryId, 'other', usage.otherBytes),
    ];
  }

  @override
  String wireKindOf(StorageEntryUsage entry) =>
      entry.deletable ? kLegacyWireKind : StorageFilesOwner.kReadOnlyWireKind;

  @override
  String titleOf(StorageEntryUsage entry) => switch (entry.id) {
    kSharedEntryId => t.storage_entry_interconnect_shared_label,
    kSrsEntryId => t.storage_entry_interconnect_srs_label,
    kLegacyEntryId => t.storage_entry_interconnect_legacy_label(
      n: entry.itemCount,
    ),
    kOtherEntryId => t.storage_entry_interconnect_other_label,
    _ => entry.label,
  };

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) => StorageDeletePrompt(
    body: t.storage_entry_interconnect_legacy_confirm_body,
    // 一次性整批清理，不是删某个对象：给明确的文字动作。
    actionLabel: t.storage_entry_interconnect_legacy_clean_action,
  );

  @override
  StorageEntryBlock? get deleteBlock {
    final ObservedCondition? host = hostRunning;
    if (host == null) return null;
    return StorageEntryBlock(
      reasonOf: (StorageEntryUsage entry) => entry.deletable && host.isActive()
          ? t.storage_entry_interconnect_legacy_host_running
          : null,
      changes: listenableChanges(host.changes),
    );
  }

  @override
  bool get deletesPlainFiles => false;

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async {
    final List<String> removed = await prune(entry.paths.single);
    // 原语自身吞错（被占用的目录只记日志）：删掉的少于扫描时数到的 = 部分失败，
    // 如实告诉用户；host 下次启动还会再收一遍。
    final int left = entry.itemCount - removed.length;
    return StorageEntryDeleteOutcome(
      failure: left > 0
          ? t.storage_entry_interconnect_legacy_partial(n: left)
          : null,
      changed: removed.isNotEmpty,
    );
  }
}

// ── 字幕生成任务 ────────────────────────────────────────────────────────────

/// 字幕生成任务（`<support>/asr_jobs`）的所有者：整个区域由它枚举。
///
/// 布局来自各管线自己声明的 [AsrJobTree]（视频字幕管线、音乐字幕），不是这里抄的一份：
/// 任务缓存每个任务一条、可删（重跑即得）；已登记的产物（原盘字幕、歌词库登记的字幕）
/// 只读——裸删会留下悬空的字幕选择，原盘的随库行删除回收。
class SubtitleJobsStorageOwner extends StorageAreaOwner {
  const SubtitleJobsStorageOwner({
    required this.files,
    this.trees = const <AsrJobTree>[
      kVideoSubtitleJobTree,
      kMusicSubtitleJobTree,
    ],
  });

  /// 任务缓存的删除就是删路径。
  final StorageEntryOwner files;

  final List<AsrJobTree> trees;

  @override
  StorageCategoryId get category => StorageCategoryId.subtitleJobs;

  @override
  Set<StorageArea> get exhaustiveAreas => const <StorageArea>{
    EngineStorageArea.asrJobs,
  };

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    final String root = EngineStorageArea.asrJobs.pathUnder(
      context.support.path,
    );
    final List<AsrJobTree> jobTrees = trees;
    final List<({AsrJobEntry entry, int bytes})> listed = await context
        .computedUnder(
          root,
          () => <({AsrJobEntry entry, int bytes})>[
            for (final AsrJobEntry entry in listAsrJobEntriesSync(
              root,
              jobTrees,
            ))
              (entry: entry, bytes: treeBytesSync(entry.path)),
          ],
        );
    return <StorageClaim>[
      for (final (:AsrJobEntry entry, :int bytes) in listed)
        StorageClaim(
          id: entry.path,
          label: entry.label,
          owner: files,
          paths: <String>[entry.path],
          bytes: bytes,
          deletability: entry.registeredOutput
              ? StorageEntryDeletability.no
              : EngineStorageArea.asrJobs.entryDeletability,
        ),
    ];
  }
}

// ── 朗读合成缓存 ─────────────────────────────────────────────────────────────

/// 朗读合成音频缓存（`<support>/tts_cache`）的所有者：整个缓存是一条明细。
///
/// 缓存里是按句子哈希命名的扁平文件，逐个列出来没有意义；能不能删也不是文件级的——
/// 正在朗读 / 制卡引用着的句子被缓存自己钉住（`TtsAudioCache.pin`）。所以删除走缓存
/// 自己的清空原语（跳过钉住的与正在写的），有句子钉着时整条先不让删。
class TtsCacheStorageOwner extends StorageAreaOwner with StorageEntryOwner {
  const TtsCacheStorageOwner({
    required this.clear,
    required this.inUse,
    required this.inUseChanges,
  });

  /// 清空未被使用的缓存（真实现 `TtsAudioCache.clear`）。
  final Future<void> Function() clear;

  /// 此刻有没有句子被钉着（真实现 `TtsAudioCache.hasPins`）。
  final bool Function() inUse;

  /// [inUse] 可能变了（真实现 `TtsServices.cacheUsageChanges`：缓存的钉住集合由空变
  /// 非空、由非空变空）。
  final Stream<void> Function() inUseChanges;

  /// 线上 `kind` 名。
  static const String kWireKind = 'ttsCache';

  @override
  StorageCategoryId get category => AppStorageArea.ttsCache.category;

  @override
  Set<StorageArea> get exhaustiveAreas => const <StorageArea>{
    AppStorageArea.ttsCache,
  };

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    final String root = AppStorageArea.ttsCache.pathUnder(context.support.path);
    final List<StorageChild> files = await context.childrenOf(root);
    if (files.isEmpty) return const <StorageClaim>[];
    return <StorageClaim>[
      StorageClaim(
        id: root,
        label: p.basename(root),
        owner: this,
        paths: <String>[root],
        bytes: files.fold<int>(0, (int sum, StorageChild f) => sum + f.bytes),
        // 区域级登记是只读（没接所有者时不许裸删）；按条目放开是所有者的判定。
        deletability: StorageEntryDeletability.confirm,
        itemCount: files.length,
      ),
    ];
  }

  @override
  String wireKindOf(StorageEntryUsage entry) => kWireKind;

  @override
  String titleOf(StorageEntryUsage entry) => t.storage_entry_tts_cache_label;

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) =>
      StorageDeletePrompt(body: t.storage_entry_delete_tts_cache_confirm_body);

  @override
  StorageEntryBlock get deleteBlock => StorageEntryBlock(
    reasonOf: (StorageEntryUsage _) =>
        inUse() ? t.storage_entry_tts_cache_in_use : null,
    changes: inUseChanges(),
  );

  /// 删除走缓存自己的清空原语，不是裸删路径。
  @override
  bool get deletesPlainFiles => false;

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async {
    await clear();
    return const StorageEntryDeleteOutcome(failure: null, changed: true);
  }
}

// ── EPUB 插图索引缓存 ────────────────────────────────────────────────────────

/// EPUB 插图索引缓存（`<support>/epub_image_index`）的所有者：整个缓存是一条明细。
///
/// 缓存的读 / 替换 / 删除走目录里的锁文件互斥（fushi_engine
/// `epub_image_index_cache.dart`，BUG-3519），所以条目枚举与删除都用缓存自己的原语：
/// 锁文件不是条目（不计数、不列出、不删），清空在排他锁里做——阅读器 / 书架插图库的
/// 后台 isolate 正读着某本书的索引时，这里等它读完再删，不会留下「部分未删」，也不会
/// 把互斥协议本身删掉。
class EpubImageIndexStorageOwner extends StorageAreaOwner
    with StorageEntryOwner {
  const EpubImageIndexStorageOwner({this.clear = _clearInBackground});

  /// 清空缓存目录（真实现 fushi_engine `clearEpubImageIndexCache`，放后台 isolate：
  /// 它会阻塞着等目录锁）。
  final Future<EpubImageIndexClearResult> Function(String cacheDir) clear;

  static Future<EpubImageIndexClearResult> _clearInBackground(
    String cacheDir,
  ) => runIsolateWithRoots(() => clearEpubImageIndexCache(Directory(cacheDir)));

  /// 线上 `kind` 名。
  static const String kWireKind = 'epubImageIndex';

  @override
  StorageCategoryId get category => EngineStorageArea.epubImageIndex.category;

  @override
  Set<StorageArea> get exhaustiveAreas => const <StorageArea>{
    EngineStorageArea.epubImageIndex,
  };

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    final String root = EngineStorageArea.epubImageIndex.pathUnder(
      context.support.path,
    );
    final ({int count, int bytes}) usage = await context.computedUnder(
      root,
      () => measureEpubImageIndexCache(Directory(root)),
    );
    if (usage.count == 0) return const <StorageClaim>[];
    return <StorageClaim>[
      StorageClaim(
        id: root,
        label: p.basename(root),
        owner: this,
        paths: <String>[root],
        bytes: usage.bytes,
        // 区域级登记是只读（没接所有者时不许裸删）；按条目放开是所有者的判定。
        deletability: StorageEntryDeletability.confirm,
        itemCount: usage.count,
      ),
    ];
  }

  @override
  String wireKindOf(StorageEntryUsage entry) => kWireKind;

  @override
  String titleOf(StorageEntryUsage entry) =>
      t.storage_entry_epub_image_index_label;

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) => StorageDeletePrompt(
    body: t.storage_entry_delete_epub_image_index_confirm_body,
  );

  /// 删除走缓存自己的清空原语（持目录锁），不是裸删路径。
  @override
  bool get deletesPlainFiles => false;

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async {
    final EpubImageIndexClearResult result = await clear(entry.paths.single);
    return StorageEntryDeleteOutcome(
      failure: result.failures.isEmpty ? null : result.failures.join('; '),
      changed: result.deleted > 0,
    );
  }
}

// ── 封面 ────────────────────────────────────────────────────────────────────

/// 一张封面是怎么来的——存储页按条目放开删除的**唯一**判据（BUG-5613 之后封面区域
/// 整体只读；拍板台 design-arch-b1-cover-anime4k 起按来源放开）。
enum StorageCoverOrigin {
  /// app 自动生成的（自动截帧、刮削下载、远程目录图缓存）：可删；删的时候同一个库事务
  /// 清掉指着它的引用，需要时由生产方重新生成。
  generated,

  /// 用户自己定的（手选图片 / 手动抽帧、目录 sidecar、亲手选定的刮削图）：只读。
  userChosen,

  /// 来源没有记录（存量数据、分不清是谁定的）：按用户资产只读（fail closed）。
  unrecorded,
}

/// 一个封面岛列出的一条引用：库里某一行指着的封面文件与它的来源。
class StorageCoverRef {
  const StorageCoverRef({
    required this.path,
    required this.label,
    required this.origin,
    this.companionPaths = const <String>[],
  });

  /// 封面文件的本机绝对路径。
  final String path;

  /// 指着它的那一行的显示名（视频标题 / 专辑名 / 游戏名 / 书名）。
  final String label;

  final StorageCoverOrigin origin;

  /// 与这张封面同生同灭、和它放在同一目录的伴随文件（刮削层的来源记录 `<封面>.json`）：
  /// 计入这一条的体积，由同一个删除原语一起删。
  final List<String> companionPaths;
}

/// 一个媒体岛（视频 / 音乐 / 游戏 / 书的刮削层）的封面区域的所有者：岛只回答两件事——库里哪些行指着
/// 哪张封面、各自的来源是什么（[covers]），以及「删一张生成的封面」的原语（[release]，
/// 同一个库事务里清掉指着它的引用）。可删性**只**由来源推出（[enumerate] 在这里写死，
/// 岛不能自己给可删性）：一个文件被几行指着时，全部是 [StorageCoverOrigin.generated]
/// 才可删，有一行是用户定的 / 来源没记录就整条只读。
///
/// 每个封面区域要么有一个岛认领，要么在 `kCoverAreasWithoutRecordedOrigin` 里写明
/// 为什么还认不出来源（守卫 `storage_owner_model_guard_test.dart`）。
abstract class CoverStorageOwner extends StorageAreaOwner
    with StorageEntryOwner {
  const CoverStorageOwner();

  /// 这个岛的封面区域（登记表里的 [StorageCategoryId.covers] 区域）。
  StorageArea get area;

  /// 线上 `kind` 名（控制通道 ls，冻结）。
  String get wireKind;

  /// 封面文件放在区域根下的哪个子目录（相对路径；默认就是区域根）。书的刮削层住在
  /// `thumbnails/scraped/`，与同区域根下用户手设的 override 缩略图分开。
  String get coverSubdirectory => '';

  /// 封面目录下**没有任何行指着**的直接子文件是不是也都是生成物（例如音乐封面区域只放
  /// 刮削下载与远程目录图缓存）。是的话它们以 [StorageCoverOrigin.generated] 成明细；
  /// 否则（视频封面区域还放着来源账本 `cover_meta.json`、合集封面子目录）留给扫描器
  /// 按区域登记铺成只读子项。
  bool get unreferencedFilesAreGenerated => false;

  /// 库里指着本区域封面的行。
  Future<List<StorageCoverRef>> covers();

  /// 删 [path] 这张生成的封面（连同它的伴随文件）：同一个库事务里清掉指着它的引用（文件
  /// 随后由账本回收或由岛自己删）。删之前岛要重读来源，此刻不是生成物就不动。返回 null =
  /// 成功，否则是给用户看的失败原因。
  Future<String?> release(String path);

  @override
  StorageCategoryId get category => area.category;

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    final String root = area.pathUnder(_storageRootPath(context, area.root));
    final String dir = coverSubdirectory.isEmpty
        ? root
        : p.join(root, coverSubdirectory);
    // 只认领封面目录的直接子文件：用扫描器已经列好、量好的那份，不另做 IO；指针指到
    // 盘上已经不在的文件（悬空引用）不成明细。
    final Map<String, StorageChild> files = <String, StorageChild>{
      for (final StorageChild child in await context.childrenOf(dir))
        if (child.isFile) p.normalize(child.path): child,
    };
    final Map<String, List<StorageCoverRef>> byPath =
        <String, List<StorageCoverRef>>{};
    final Set<String> companions = <String>{};
    for (final StorageCoverRef ref in await covers()) {
      final String key = p.normalize(ref.path);
      if (!files.containsKey(key)) continue;
      (byPath[key] ??= <StorageCoverRef>[]).add(ref);
      companions.addAll(ref.companionPaths.map(p.normalize));
    }
    return <StorageClaim>[
      for (final MapEntry<String, StorageChild> file in files.entries)
        if (byPath[file.key] case final List<StorageCoverRef> refs)
          _claim(
            file.value,
            companions: <StorageChild>[
              for (final String c in <String>{
                for (final StorageCoverRef r in refs)
                  ...r.companionPaths.map(p.normalize),
              })
                if (files[c] case final StorageChild child) child,
            ],
            label: <String>{
              for (final StorageCoverRef r in refs) r.label,
            }.join(' / '),
            generated: refs.every(
              (StorageCoverRef r) => r.origin == StorageCoverOrigin.generated,
            ),
          )
        else if (unreferencedFilesAreGenerated &&
            !companions.contains(file.key))
          _claim(
            file.value,
            label: '${p.basename(dir)}/${p.basename(file.value.path)}',
            generated: true,
          ),
    ];
  }

  StorageClaim _claim(
    StorageChild file, {
    required String label,
    required bool generated,
    List<StorageChild> companions = const <StorageChild>[],
  }) => StorageClaim(
    id: file.path,
    label: label,
    owner: this,
    paths: <String>[file.path, for (final StorageChild c in companions) c.path],
    bytes: companions.fold<int>(
      file.bytes,
      (int sum, StorageChild c) => sum + c.bytes,
    ),
    deletability: generated
        ? StorageEntryDeletability.confirm
        : StorageEntryDeletability.no,
  );

  @override
  String wireKindOf(StorageEntryUsage entry) => wireKind;

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) => StorageDeletePrompt(
    body: t.storage_entry_delete_generated_cover_confirm_body,
  );

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async =>
      StorageEntryDeleteOutcome.of(await release(entry.id));
}

/// [root] 在这一轮扫描里的本机路径（封面区域只会挂在这三个持久根下）。
String _storageRootPath(StorageScanContext context, StorageRootId root) =>
    switch (root) {
      StorageRootId.documents => context.documents.path,
      StorageRootId.support => context.support.path,
      StorageRootId.platformSupport => context.platformSupport.path,
      _ => throw StateError('cover area under unsupported root $root'),
    };

/// 视频封面的来源 → 存储页判据：只有来源记录明确是自动截帧（[CoverOrigin.autoFrame]）
/// 的可删；用户定的（[CoverOriginDisplay.isUserChosen]）只读；没有记录（存量数据）、
/// 历史在线刮削（由刮削资料清理按内容摘要收）与清理中间态都按来源没记录只读。
StorageCoverOrigin storageCoverOriginOfVideo(CoverMeta? meta) =>
    switch (meta?.origin) {
      CoverOrigin.autoFrame => StorageCoverOrigin.generated,
      final CoverOrigin origin when origin.isUserChosen =>
        StorageCoverOrigin.userChosen,
      _ => StorageCoverOrigin.unrecorded,
    };

/// 一条视频封面引用（`video_books.cover_path`）。
typedef StorageVideoCoverRow = ({
  String bookUid,
  String title,
  String coverPath,
});

/// 视频封面区域（`<documents>/video_covers`）的岛：视频行指着的封面按来源记录
/// （`cover_meta.json`）判定；删除走引擎的 [AutoFrameCoverReleaseResult] 那条原语
/// （与手选封面、自动抽帧同一对门，门内重读来源、库事务里条件清指针，文件由受管文件
/// 账本回收，入库后增强的封面作业按需重新抽帧）。
class VideoCoverStorageOwner extends CoverStorageOwner {
  const VideoCoverStorageOwner({
    required this.rows,
    required this.coverMeta,
    required this.releaseCover,
  });

  /// 有封面指针的视频行（真实现 `FushiDatabase.allVideoBookCoverPaths`）。
  final Future<List<StorageVideoCoverRow>> Function() rows;

  /// 来源记录快照（真实现 `CoverMetaStore.all`）。
  final Future<Map<String, CoverMeta>> Function() coverMeta;

  /// 删一条视频行的自动截帧封面（真实现 `releaseAutoFrameVideoCover`）。
  final Future<AutoFrameCoverReleaseResult> Function(
    String bookUid,
    String coverPath,
  )
  releaseCover;

  static const String kWireKind = 'videoCover';

  @override
  StorageArea get area => EngineStorageArea.videoCovers;

  @override
  String get wireKind => kWireKind;

  @override
  Future<List<StorageCoverRef>> covers() async {
    final Map<String, CoverMeta> meta = await coverMeta();
    return <StorageCoverRef>[
      for (final StorageVideoCoverRow row in await rows())
        StorageCoverRef(
          path: row.coverPath,
          label: row.title,
          origin: storageCoverOriginOfVideo(meta[row.bookUid]),
        ),
    ];
  }

  @override
  Future<String?> release(String path) async {
    final List<StorageVideoCoverRow> pointing = <StorageVideoCoverRow>[
      for (final StorageVideoCoverRow row in await rows())
        if (p.equals(row.coverPath, path)) row,
    ];
    // 列出之后指针全换走了：要删的那张封面已经没人指着，账本自己会回收。
    for (final StorageVideoCoverRow row in pointing) {
      final String? failure = switch (await releaseCover(row.bookUid, path)) {
        AutoFrameCoverReleaseResult.released => null,
        AutoFrameCoverReleaseResult.notAutoFrame =>
          t.storage_entry_cover_not_generated,
        AutoFrameCoverReleaseResult.pointerChanged =>
          t.storage_entry_cover_changed,
        AutoFrameCoverReleaseResult.referencedElsewhere =>
          t.storage_entry_cover_referenced_elsewhere,
        AutoFrameCoverReleaseResult.maintenanceActive =>
          t.video_scrape_maintenance_active,
      };
      if (failure != null) return '${row.title}: $failure';
    }
    return null;
  }
}

/// 一条音乐封面引用（`music_albums.cover_path`）。
typedef StorageMusicCoverRow = ({
  String albumUid,
  String title,
  String coverPath,
});

/// 音乐封面区域（`<documents>/music_covers`）的岛：这里只放 app 生成的图（MusicBrainz /
/// DLsite 刮削下载、远程曲库的目录图缓存；用户自己放的目录图在曲库目录里、不在这），
/// 所以每个文件都是 [StorageCoverOrigin.generated]，没有行指着的残留也一样。
///
/// 删除：先在一个库事务里清掉指着它的专辑封面与播放记录快照封面
/// （[FushiDatabase.releaseGeneratedMusicCover]），提交后再删文件（`music_covers` 不归
/// 受管文件账本）——库里不会留下指向已删文件的行；重新识别 / 重扫时再生成。
class MusicCoverStorageOwner extends CoverStorageOwner {
  const MusicCoverStorageOwner({
    required this.rows,
    required this.releaseCover,
  });

  /// 有封面指针的专辑（真实现 `FushiDatabase.allMusicAlbumCoverPaths`）。
  final Future<List<StorageMusicCoverRow>> Function() rows;

  /// 删一张生成的音乐封面（真实现 [releaseGeneratedMusicCoverFile]）。
  final Future<String?> Function(String coverPath) releaseCover;

  static const String kWireKind = 'musicCover';

  @override
  StorageArea get area => EngineStorageArea.musicCovers;

  @override
  String get wireKind => kWireKind;

  @override
  bool get unreferencedFilesAreGenerated => true;

  @override
  Future<List<StorageCoverRef>> covers() async => <StorageCoverRef>[
    for (final StorageMusicCoverRow row in await rows())
      StorageCoverRef(
        path: row.coverPath,
        label: row.title,
        origin: StorageCoverOrigin.generated,
      ),
  ];

  @override
  Future<String?> release(String path) => releaseCover(path);
}

/// [MusicCoverStorageOwner] 的真实删除原语：库事务清引用 → 释放图片缓存句柄 → 删文件 →
/// 驱逐解码缓存。
Future<String?> releaseGeneratedMusicCoverFile(
  FushiDatabase db,
  String coverPath,
) async {
  final CoverReleaseOutcome outcome = await db.releaseGeneratedMusicCover(
    rootRegistry.toStored(coverPath),
  );
  if (outcome != CoverReleaseOutcome.released) {
    return t.storage_entry_cover_referenced_elsewhere;
  }
  final File file = File(coverPath);
  await releaseImageCacheBeforeDelete(file);
  final String? failure = await deleteStorageDerivedFiles(<String>[coverPath]);
  await evictImageCacheForFile(file);
  return failure;
}

/// 游戏封面的来源 → 存储页判据：自动获取的目录图 / exe 图标、自动补齐的刮削图可删；
/// 用户挑的本地图片、亲手选中的刮削图只读；没有记录（v187 之前的存量）按用户资产只读。
StorageCoverOrigin storageCoverOriginOfGame(GalgameCoverOrigin? origin) =>
    switch (origin) {
      null => StorageCoverOrigin.unrecorded,
      final GalgameCoverOrigin o when o.isGenerated =>
        StorageCoverOrigin.generated,
      _ => StorageCoverOrigin.userChosen,
    };

/// 一条游戏封面引用（`galgames.cover_path` + `cover_origin`）。
typedef StorageGameCoverRow = ({
  String gameId,
  String title,
  String coverPath,
  GalgameCoverOrigin? origin,
});

/// 游戏封面区域（`<documents>/game_covers`）的岛：手选与自动获取的封面同名混放，来源记在
/// 行上（`galgames.cover_origin`，v187）。删除走 [releaseGeneratedGameCoverFile]：在该游戏
/// 的封面锁里、库事务内重读指针与来源，仍是这张生成的封面才成对清空；文件由受管文件账本
/// 回收（`cover_path` 有账本声明），自动补封面 / 自动刮削在没有可用封面时重新生成。
class GameCoverStorageOwner extends CoverStorageOwner {
  const GameCoverStorageOwner({required this.rows, required this.releaseCover});

  /// 有封面指针的游戏（真实现 `FushiDatabase.allGalgameCoverRows`）。
  final Future<List<StorageGameCoverRow>> Function() rows;

  /// 删一个游戏的生成封面（真实现 [releaseGeneratedGameCoverFile]）。
  final Future<String?> Function(String gameId, String coverPath) releaseCover;

  static const String kWireKind = 'gameCover';

  @override
  StorageArea get area => AppStorageArea.gameCovers;

  @override
  String get wireKind => kWireKind;

  @override
  Future<List<StorageCoverRef>> covers() async => <StorageCoverRef>[
    for (final StorageGameCoverRow row in await rows())
      StorageCoverRef(
        path: row.coverPath,
        label: row.title,
        origin: storageCoverOriginOfGame(row.origin),
      ),
  ];

  @override
  Future<String?> release(String path) async {
    for (final StorageGameCoverRow row in await rows()) {
      if (!p.equals(row.coverPath, path)) continue;
      final String? failure = await releaseCover(row.gameId, path);
      if (failure != null) return '${row.title}: $failure';
    }
    // 列出之后指针全换走了：要删的那张已经没人指着，账本自己会回收。
    return null;
  }
}

/// [GameCoverStorageOwner] 的真实删除原语：与换封面同一把锁（[GalgameCoverLock]）里做
/// 库事务（[FushiDatabase.releaseGeneratedGalgameCover]），成功后驱逐解码缓存并通知游戏库
/// 重载（[onReleased]）。文件由受管文件账本的回收器删。
Future<String?> releaseGeneratedGameCoverFile(
  FushiDatabase db, {
  required String gameId,
  required String coverPath,
  Future<void> Function()? onReleased,
}) async {
  final CoverReleaseOutcome outcome = await GalgameCoverLock.run(
    gameId,
    () => db.releaseGeneratedGalgameCover(
      gameId: gameId,
      coverPath: rootRegistry.toStored(coverPath),
    ),
  );
  switch (outcome) {
    case CoverReleaseOutcome.released:
      await evictImageCacheForFile(File(coverPath));
      await onReleased?.call();
      return null;
    case CoverReleaseOutcome.notGenerated:
      return t.storage_entry_cover_not_generated;
    case CoverReleaseOutcome.pointerChanged:
      return t.storage_entry_cover_changed;
    case CoverReleaseOutcome.referencedElsewhere:
      return t.storage_entry_cover_referenced_elsewhere;
  }
}

/// 书的刮削层来源 → 存储页判据：自动匹配写下的刮削层是生成物，可删（重刮再生成）；系列是
/// 用户钉死的（[BookArtLayer.pinned]）算用户亲手定的，只读。
StorageCoverOrigin storageCoverOriginOfBookArt(BookArtLayer layer) =>
    layer.pinned ? StorageCoverOrigin.userChosen : StorageCoverOrigin.generated;

/// 书籍缩略图区域（`<documents>/thumbnails`）的岛：只认领刮削层的卷封面
/// （`scraped/<sha1(bookKey)>`，伴随来源记录 `<封面>.json`），每本书一条；删除走
/// [BookArtStore.remove]（卷封面 + 记录，撤掉本层贴在书背景图上的横幅）。同区域根下用户手设的
/// override 缩略图、系列横幅与撤销备份不归它，照区域登记只读。
class BookArtStorageOwner extends CoverStorageOwner {
  const BookArtStorageOwner({
    required this.layers,
    required this.layerAt,
    required this.removeLayer,
    required this.titles,
  });

  /// 盘上每本书的刮削层（真实现 [BookArtStore.layers]）。
  final Future<List<BookArtLayer>> Function() layers;

  /// 重读一张卷封面所属的刮削层（真实现 [BookArtStore.layerAt]）。
  final Future<BookArtLayer?> Function(String coverPath) layerAt;

  /// 删一本书的刮削层（真实现 [BookArtStore.remove]）。
  final Future<void> Function(String bookKey) removeLayer;

  /// bookKey → 书名（库里没有这本书的用系列名 / 卷号拼）。
  final Future<Map<String, String>> Function() titles;

  static const String kWireKind = 'bookArtCover';

  @override
  StorageArea get area => AppStorageArea.thumbnails;

  @override
  String get wireKind => kWireKind;

  @override
  String get coverSubdirectory => 'scraped';

  @override
  Future<List<StorageCoverRef>> covers() async {
    final Map<String, String> byKey = await titles();
    return <StorageCoverRef>[
      for (final BookArtLayer layer in await layers())
        StorageCoverRef(
          path: layer.coverPath,
          companionPaths: <String>[layer.recordPath],
          label: byKey[layer.bookKey] ?? _bookArtFallbackLabel(layer),
          origin: storageCoverOriginOfBookArt(layer),
        ),
    ];
  }

  @override
  Future<String?> release(String path) async {
    final BookArtLayer? layer = await layerAt(path);
    // 列出之后记录没了（书删了 / 用户在编辑弹窗里清掉了）：已经是目标状态。
    if (layer == null) return null;
    if (storageCoverOriginOfBookArt(layer) != StorageCoverOrigin.generated) {
      return t.storage_entry_cover_not_generated;
    }
    try {
      await removeLayer(layer.bookKey);
    } on FileSystemException catch (e) {
      return '${p.basename(path)}: $e';
    }
    return null;
  }
}

String _bookArtFallbackLabel(BookArtLayer layer) {
  final num? volume = layer.volume;
  final String series = layer.seriesTitle.isEmpty
      ? layer.bookKey
      : layer.seriesTitle;
  return volume == null ? series : '$series #$volume';
}

/// 封面区域里还认不出来源、因此整区只读的（区域 id → 原因）。补上来源记录、写好岛之后
/// 从这里删掉、加进 `StorageUsageActions` 的封面岛（守卫核对两边加起来正好是全部封面
/// 区域）。目前每个封面区域都有岛。
const Map<String, String> kCoverAreasWithoutRecordedOrigin = <String, String>{};

// ── Anime4K 预设（着色器）───────────────────────────────────────────────────

/// 着色器区域（`<documents>/mpv_shaders`）里 Anime4K 预设的所有者：本 app 下载的预设
/// 文件聚成**一条**明细（[anime4kManifestFileNames] 认名字），删除走着色器模块自己的
/// 原语 [deleteAnime4kPresetFiles]（只删清单内文件），恢复走视频设置的下载入口。
///
/// 用户自导入的着色器与预设同目录混放，不归它：它们照旧以区域登记的只读子项出现，
/// 只在视频页的着色器管理里删。
class Anime4kPresetsStorageOwner extends StorageAreaOwner
    with StorageEntryOwner {
  const Anime4kPresetsStorageOwner({
    this.deletePresetFiles = deleteAnime4kPresetFiles,
  });

  /// 删除原语（默认 [deleteAnime4kPresetFiles]；返回 null = 成功）。
  final Future<String?> Function(List<String> paths) deletePresetFiles;

  /// 线上 `kind` 名（控制通道 ls，冻结）。
  static const String kWireKind = 'anime4kPresets';

  /// 聚合条目的域内主键。
  static const String kEntryId = 'anime4k-presets';

  @override
  StorageCategoryId get category => AppStorageArea.mpvShaders.category;

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    final String root = AppStorageArea.mpvShaders.pathUnder(
      context.documents.path,
    );
    // 用扫描器已经列好的那份直接子项（大小一起量好了），不另做 IO。
    final List<StorageChild> presets = <StorageChild>[
      for (final StorageChild child in await context.childrenOf(root))
        if (child.isFile && isAnime4kPresetFile(child.path)) child,
    ];
    if (presets.isEmpty) return const <StorageClaim>[];
    return <StorageClaim>[
      StorageClaim(
        id: kEntryId,
        label: '${p.basename(root)}/Anime4K_*.glsl',
        owner: this,
        paths: <String>[for (final StorageChild c in presets) c.path],
        bytes: presets.fold<int>(0, (int sum, StorageChild c) => sum + c.bytes),
        // 区域级登记是只读（混着用户导入的着色器）；预设这几个文件由所有者按条目放开。
        deletability: StorageEntryDeletability.confirm,
        itemCount: presets.length,
      ),
    ];
  }

  @override
  String wireKindOf(StorageEntryUsage entry) => kWireKind;

  @override
  String titleOf(StorageEntryUsage entry) =>
      t.storage_entry_anime4k_presets_label(n: entry.itemCount);

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) => StorageDeletePrompt(
    body: t.storage_entry_delete_anime4k_presets_confirm_body,
  );

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async =>
      StorageEntryDeleteOutcome.of(await deletePresetFiles(entry.paths));
}

// ── 还原点 ──────────────────────────────────────────────────────────────────

/// 还原点目录（`<support>/restore_points`，[AppStorageArea.restorePoints]）的所有者：整个
/// 目录是一条带名字的只读明细。回滚与删除归还原点自己的流程（「数据与恢复」页、保留策略
/// 自动清旧点），存储页不给裸删——裸删会把回滚日志进行到一半的还原点一起删掉。
class RestorePointsStorageOwner extends StorageAreaOwner
    with StorageEntryOwner {
  const RestorePointsStorageOwner();

  /// 条目的域内主键。
  static const String kEntryId = 'restore-points';

  @override
  StorageCategoryId get category => AppStorageArea.restorePoints.category;

  @override
  Set<StorageArea> get exhaustiveAreas => const <StorageArea>{
    AppStorageArea.restorePoints,
  };

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    final String root = AppStorageArea.restorePoints.pathUnder(
      context.support.path,
    );
    final bool exists = (await context.childrenOf(
      context.support.path,
    )).any((StorageChild child) => p.equals(child.path, root));
    if (!exists) return const <StorageClaim>[];
    return <StorageClaim>[
      StorageClaim(
        id: kEntryId,
        // 路径形状的身份串兜底，显示名见 [titleOf]。
        label: '${p.basename(context.support.path)}/${p.basename(root)}',
        owner: this,
        paths: <String>[root],
        deletability: StorageEntryDeletability.no,
      ),
    ];
  }

  @override
  String wireKindOf(StorageEntryUsage entry) =>
      StorageFilesOwner.kReadOnlyWireKind;

  @override
  String titleOf(StorageEntryUsage entry) =>
      t.storage_entry_restore_points_label;

  /// 只读明细：页面与控制通道都不会走到删除，这两项只为满足接口。
  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) =>
      StorageDeletePrompt(body: t.storage_entry_delete_files_confirm_body);

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async =>
      throw StateError('restore points are read-only in storage');
}

// ── 本地语音合成引擎 ─────────────────────────────────────────────────────────

/// 一个本地一键部署的语音合成引擎在存储页眼里的样子（由 `StorageUsageActions` 从
/// `TtsServices` 的引擎对象接出来，这里不依赖引擎类型）。
class LocalTtsEngineRef {
  const LocalTtsEngineRef({
    required this.label,
    required this.installDir,
    required this.canDeleteFiles,
    required this.isBusy,
    required this.busyChanges,
    required this.remove,
  });

  /// 引擎名（专有名词，不翻译）。
  final String label;

  /// 引擎记着的安装目录；没装 = null。
  final String? Function() installDir;

  /// 卸载时会不会真删文件：只有 app 自己装的、且记着的是专属子目录才会
  /// （引擎的 `canDeleteFiles`；用户「使用已有目录」接进来的不归存储页删）。
  final bool Function() canDeleteFiles;

  /// 服务正在运行 / 正在安装。
  final bool Function() isBusy;

  /// [isBusy] 可能变了（引擎自己的变化通知：服务起停、安装开始 / 结束都经它转发）。
  final Stream<void> Function() busyChanges;

  /// 引擎自己的卸载原语（停服务、删专属目录、忘掉记录）。
  final Future<void> Function() remove;
}

/// 本地语音合成引擎（GPT-SoVITS / Irodori-TTS / VOICEVOX / AivisSpeech）装在默认位置
/// 时的所有者：每个装好的引擎一条明细，删除 = 引擎自己的卸载。
///
/// 三个安装根（[EngineStorageArea.gptSovits] / [EngineStorageArea.irodoriTts] /
/// [EngineStorageArea.ttsEngines]）区域级不可删——里面还可能有用户接进来的目录、
/// 做了一半的安装；只有引擎认得、且它自己愿意删的那个专属目录才放开，运行或安装
/// 进行中先拦住。装到别的盘的引擎不占应用数据目录，不在这里出现。
class LocalTtsEnginesStorageOwner extends StorageAreaOwner
    with StorageEntryOwner {
  const LocalTtsEnginesStorageOwner({required this.engines});

  final List<LocalTtsEngineRef> Function() engines;

  /// 线上 `kind` 名。
  static const String kWireKind = 'localTtsEngine';

  static const List<StorageArea> _installRoots = <StorageArea>[
    EngineStorageArea.gptSovits,
    EngineStorageArea.irodoriTts,
    EngineStorageArea.ttsEngines,
  ];

  @override
  StorageCategoryId get category => StorageCategoryId.models;

  @override
  Set<StorageArea> get exhaustiveAreas => const <StorageArea>{};

  @override
  Future<List<StorageClaim>> enumerate(StorageScanContext context) async {
    final List<String> roots = <String>[
      for (final StorageArea area in _installRoots)
        area.pathUnder(context.support.path),
    ];
    return <StorageClaim>[
      for (final LocalTtsEngineRef engine in engines())
        if (engine.installDir() case final String dir
            when engine.canDeleteFiles() &&
                roots.any(
                  (String root) => PathContainment.local(root).contains(dir),
                ))
          StorageClaim(
            id: dir,
            label: engine.label,
            owner: this,
            paths: <String>[dir],
          ),
    ];
  }

  LocalTtsEngineRef? _engineOf(StorageEntryUsage entry) {
    for (final LocalTtsEngineRef engine in engines()) {
      final String? dir = engine.installDir();
      if (dir != null && p.equals(dir, entry.id)) return engine;
    }
    return null;
  }

  @override
  String wireKindOf(StorageEntryUsage entry) => kWireKind;

  @override
  String titleOf(StorageEntryUsage entry) => entry.label;

  @override
  StorageDeletePrompt promptOf(StorageEntryUsage entry) =>
      StorageDeletePrompt(body: t.storage_entry_delete_tts_engine_confirm_body);

  @override
  StorageEntryBlock get deleteBlock => StorageEntryBlock(
    reasonOf: (StorageEntryUsage entry) => (_engineOf(entry)?.isBusy() ?? false)
        ? t.storage_entry_tts_engine_busy
        : null,
    changes: mergedChanges(<Stream<void>>[
      for (final LocalTtsEngineRef engine in engines()) engine.busyChanges(),
    ]),
  );

  @override
  bool get deletesPlainFiles => false;

  @override
  Future<StorageEntryDeleteOutcome> delete(StorageEntryUsage entry) async {
    final LocalTtsEngineRef? engine = _engineOf(entry);
    // 引擎已经不记着这个目录（别处刚卸载过）= 目标状态已达成。
    if (engine == null) {
      return const StorageEntryDeleteOutcome(failure: null, changed: true);
    }
    await engine.remove();
    final bool left = await Directory(entry.id).exists();
    return StorageEntryDeleteOutcome(
      failure: left ? t.storage_entry_tts_engine_delete_incomplete : null,
      changed: true,
    );
  }
}
