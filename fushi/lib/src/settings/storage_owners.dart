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
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart'
    show kVideoSubtitleJobTree;
import 'package:fushi_engine/sync/interconnect_file_box_prune.dart'
    show InterconnectSyncDataUsage, measureInterconnectSyncData;
import 'package:fushi_engine/storage/path_containment.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/music/asr/music_asr_subtitle_sink.dart'
    show kMusicSubtitleJobTree;
import 'package:fushi/src/media/video/video_shader_downloader.dart'
    show
        anime4kManifestFileNames,
        deleteAnime4kPresetFiles,
        isAnime4kPresetFile;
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
