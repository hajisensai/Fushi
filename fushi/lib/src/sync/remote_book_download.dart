/// 从远端来源（互联对端 / 云盘书库）下载**一本书**入库的唯一流程：书架页的远端卡与控制
/// 通道 `peer.book.download` 都走这里。
///
/// 任务本体挂在 app 级 [InterconnectDownloadManager]（与发起页面的存亡无关），阶段 /
/// 进度 / 落地的本地书键都报到任务上：拉正文包 → 导入入库 → 收养对端的合集归属、阅读
/// 模式、标签、显示名、进度 → 有配套有声书就接着拉。
///
/// 要读 AppModel 才做得到的事（写显示名偏好、失效 provider、弹提示）由调用方以回调给，
/// 本文件不 import 它。
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/collection_book_identity_index.dart';
import 'package:fushi_engine/sync/epub_repackage.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/sync/manga_sync_package.dart'
    show hasExportableMangaContent;
import 'package:fushi_engine/sync/pdf_sync_package.dart'
    show hasExportablePdfContent;
import 'package:fushi_engine/sync/remote_collection_adoption_service.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/sync/sync_audiobook_playback.dart'
    show AudiobookReuseMissingException;
import 'package:fushi_engine/sync/ttu_filename.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/remote_audiobook_fetch.dart';
import 'package:fushi/src/sync/remote_audiobook_revision.dart';
import 'package:fushi/src/sync/remote_audiobook_revision_store.dart';
import 'package:fushi/src/sync/remote_book_client.dart';
import 'package:fushi/src/sync/remote_download_temp_file.dart';
import 'package:fushi/src/sync/remote_video_client.dart'
    show RemoteDownloadCancelled;
import 'package:fushi/src/sync/sync_remote_channel.dart';
import 'package:fushi/src/sync/synced_book_import.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 有声书下载 / 导入失败：书本身已经入库，调用方据此与「书没下成」区分。[cause] 是底层
/// 真实异常（已记日志）；文案取它的，不把这层包装露给用户。
class RemoteBookAudiobookException implements Exception {
  const RemoteBookAudiobookException(this.cause);

  final Object cause;

  @override
  String toString() => '$cause';
}

/// 同一本书的下载任务已经在跑（别的入口起的）：这一次没有起任何下载。
class RemoteBookDownloadBusy implements Exception {
  const RemoteBookDownloadBusy(this.downloadId);

  final String downloadId;

  @override
  String toString() => 'RemoteBookDownloadBusy: $downloadId';
}

/// 下载的书在本机落地成的那本。[created] = 这一次真的新插入了书行；false = 本机原来就有
/// （复用了那一行）。
typedef RemoteBookLanding = ({String bookKey, String uid, bool created});

/// 把对端的显示名收养成本机的自定义书名（LWW：对端的改名时刻更晚才覆盖）。
typedef AdoptBookDisplayTitle =
    Future<void> Function({
      required String bookKey,
      required String title,
      required int updatedAt,
    });

/// 下载临时文件的 basename：书名净化后只留 ASCII。身份只靠父目录区分
/// （[remoteDownloadTempFile]），这里撞名无妨。
String remoteDownloadFileBaseName(String title) =>
    sanitizeTtuFilename(title).replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');

/// 远端下载临时落点（BUG-3337）：按**任务身份** [identity] 分目录，目录建好再返回。
Future<File> prepareRemoteDownloadFile({
  required StorageArea area,
  required String identity,
  required String fileName,
}) async {
  final File file = remoteDownloadTempFile(
    root: await AppPaths.areaDirectory(area),
    identity: identity,
    fileName: fileName,
  );
  await file.parent.create(recursive: true);
  return file;
}

/// 随书有声书包的临时落点。
Future<File> remoteBookAudiobookFile(RemoteBookInfo book) =>
    prepareRemoteDownloadFile(
      area: AppStorageArea.remoteAudiobookDownloadsTemp,
      identity: InterconnectDownloadManager.bookTaskId(book.downloadId),
      fileName: '${remoteDownloadFileBaseName(book.title)}.fushiaudio',
    );

/// [book] 的内容此刻还在不在本机（行在、文件没了的不算）。
bool localBookHasContent(EpubBookRow book) => switch (BookFormat.parseOrEpub(
  book.format,
)) {
  BookFormat.manga => hasExportableMangaContent(
    rootRegistry.localPathOrEmpty(book.extractDir),
  ),
  BookFormat.pdf => hasExportablePdfContent(book),
  BookFormat.epub =>
    resolveExtractedEpubRoot(rootRegistry.localPathOrEmpty(book.extractDir)) !=
        null,
};

class RemoteBookDownloader {
  RemoteBookDownloader({
    required this.db,
    required this.manager,
    required this.audiobookRoot,
    required this.adoptDisplayTitle,
    this.destination,
    this.importer,
    this.audiobookFetcher,
    this.audiobookImporter,
  });

  final FushiDatabase db;
  final InterconnectDownloadManager manager;

  /// 有声书解包落盘根目录（`<documents>/audiobooks`）；只有真有有声书包要装才取。
  final Directory Function() audiobookRoot;
  final AdoptBookDisplayTitle adoptDisplayTitle;

  /// 以下为测试注入点；null = 生产实现。
  final Future<File> Function(RemoteBookInfo book)? destination;
  final Future<String?> Function(File file)? importer;
  final Future<File> Function(String remoteBookKey)? audiobookFetcher;
  final Future<void> Function(File package, String? bookKeyOverride)?
  audiobookImporter;

  /// 这本书的任务会经过的阶段：正文 → 导入；对端有配套有声书、且来源端得出有声书
  /// （互联；云盘没有这个能力）时再加有声书阶段。不在表里的阶段任务不认，所以没有
  /// 有声书的书不会出现空的有声书阶段。
  List<InterconnectDownloadStage> _stagesOf(
    RemoteBookInfo book,
    RemoteBookClient client,
  ) => <InterconnectDownloadStage>[
    InterconnectDownloadStage.content,
    InterconnectDownloadStage.importing,
    if (book.hasAudiobook && _servesAudiobook(client))
      InterconnectDownloadStage.audiobook,
  ];

  bool _servesAudiobook(RemoteBookClient client) =>
      interconnectHostOf(client) != null ||
      audiobookFetcher != null ||
      audiobookImporter != null;

  /// 下载 [book] 并入库，任务结束时完成。
  ///
  /// 抛 [RemoteBookAudiobookException] = 书已入库、有声书没成；[RemoteDownloadCancelled]
  /// = 用户取消（已入库的部分留着）；[RemoteBookDownloadBusy] = 别处已经在下这一本，那条任务的
  /// 结局不归这次调用；其余异常 = 书没下成。
  ///
  /// [onLanded] 在书入库、合集归属写好之后调用；[onProgressAdopted] 在对端阅读进度写进
  /// 本机之后调用。两者都在任务里跑，不得假设发起页面还在。
  Future<void> download(
    RemoteBookInfo book,
    RemoteBookClient client, {
    FutureOr<void> Function(RemoteBookLanding landing)? onLanded,
    void Function()? onProgressAdopted,
  }) async {
    final File dest = await _destinationOf(book);
    // 管理器对在跑的同名任务直接返回它而不等它结束，当成「下完了」就是误报。与下一行之间没有
    // await，判完到登记之间插不进别的下载。
    if (manager.isRunning(
      InterconnectDownloadManager.bookTaskId(book.downloadId),
    )) {
      throw RemoteBookDownloadBusy(book.downloadId);
    }
    await manager.startBookDownload(
      downloadId: book.downloadId,
      title: book.displayName,
      dest: dest,
      stages: _stagesOf(book, client),
      discard: () => _discard(book, dest),
      run: (File target, {void Function(double progress)? onProgress}) => _run(
        book,
        client,
        target,
        onProgress: onProgress,
        onLanded: onLanded,
        onProgressAdopted: onProgressAdopted,
      ),
    );
  }

  Future<File> _destinationOf(RemoteBookInfo book) async =>
      await destination?.call(book) ??
      await prepareRemoteDownloadFile(
        area: AppStorageArea.remoteBookDownloadsTemp,
        identity: InterconnectDownloadManager.bookTaskId(book.downloadId),
        fileName: '${remoteDownloadFileBaseName(book.title)}.epub',
      );

  /// 放弃任务后清半成品：正文包与有声书包，各带续传用的 `.part` 与验证器侧车。
  Future<bool> _discard(RemoteBookInfo book, File dest) async {
    bool deleted = false;
    for (final File file in <File>[
      dest,
      if (book.hasAudiobook && audiobookFetcher == null)
        await remoteBookAudiobookFile(book),
    ]) {
      for (final String suffix in const <String>['', '.part', '.part.etag']) {
        final File leftover = File('${file.path}$suffix');
        if (!await leftover.exists()) continue;
        await leftover.delete();
        deleted = true;
      }
    }
    return deleted;
  }

  void _throwIfCancelled(String taskId) {
    if (manager.isCancelRequested(taskId)) {
      throw const RemoteDownloadCancelled();
    }
  }

  Future<void> _run(
    RemoteBookInfo book,
    RemoteBookClient client,
    File dest, {
    required void Function(double progress)? onProgress,
    required FutureOr<void> Function(RemoteBookLanding landing)? onLanded,
    required void Function()? onProgressAdopted,
  }) async {
    final String taskId = InterconnectDownloadManager.bookTaskId(
      book.downloadId,
    );
    await client.getRemoteBook(
      book.downloadId,
      dest,
      onProgress: onProgress,
      cancelSignal: manager.cancelSignalOf(taskId),
    );
    // 与下一行之间没有 await：过了这里取消就被拒，不会「答应了取消却照样入库」。
    _throwIfCancelled(taskId);
    manager
      ..setCommitting(taskId, true)
      ..reportStage(taskId, InterconnectDownloadStage.importing);
    final String? localBookKey = await _land(book, dest, taskId, onLanded);
    if (localBookKey != null) await _adoptBookState(book, localBookKey);
    await _adoptProgress(book, client, localBookKey);
    onProgressAdopted?.call();
    manager
      ..reportStage(taskId, InterconnectDownloadStage.audiobook)
      ..setCommitting(taskId, false);
    await downloadAudiobook(book, client, localBookKey, onProgress: onProgress);
  }

  /// 导入正文，返回本机的 bookKey（测试导入器不给键时为 null）。
  Future<String?> _land(
    RemoteBookInfo book,
    File dest,
    String taskId,
    FutureOr<void> Function(RemoteBookLanding landing)? onLanded,
  ) async {
    // 后续有声书失败可重试，已经落地的 EPUB/漫画必须复用实际行。
    final String? existingUid = (await CollectionBookIdentityIndex.load(
      db,
    )).uidByKey[book.downloadId];
    final EpubBookRow? existing = existingUid == null
        ? null
        : await db.getEpubBookByUid(existingUid);
    final bool reuse = existing != null && localBookHasContent(existing);
    // 是不是新建只认「真的插了行」，不拿前后列表比对推断。
    final Set<String> inserted = <String>{};
    final String? localBookKey = reuse
        ? existing.bookKey
        : await LibraryInsertCapture.run(db, () => _import(dest, book.title), (
            Object row,
          ) async {
            if (row is EpubBookRow) inserted.add(row.bookKey);
          });
    if (localBookKey == null) return null;
    // BUG-3452：刚从对端落地的书沿用它在对端的入库时刻。书架「最近阅读」对没有
    // 阅读记录的书回落到入库时刻、「导入时间」直接按它排；不改的话入库时刻 = 下载
    // 那一刻，对端没读过的书一下完就顶到最前，和下载前占位卡的位置（同样按 host
    // 的入库时刻排）对不上。只动这次新导入的行：已在本机的书（有声书补拉重试）
    // 是用户自己的入库记录，不改；旧 host 不带该字段时保持本机时刻。
    // 只改 importedAt（原始入库时刻）：本机开始拥有的时刻 localAddedAt 由
    // insertEpubBook 记成落地那一刻、这里不动——删除墓碑仲裁与首页「最近添加」
    // 读的是它（v118）。
    final int hostImportedAt = book.importedAt ?? 0;
    if (!reuse && hostImportedAt > 0) {
      await (db.update(db.epubBooks)
            ..where(($EpubBooksTable t) => t.bookKey.equals(localBookKey)))
          .write(EpubBooksCompanion(importedAt: Value<int>(hostImportedAt)));
    }
    final EpubBookRow? localBook = await db.getEpubBook(localBookKey);
    if (localBook != null) {
      await RemoteCollectionAdoptionService(
        db,
      ).adoptBook(book, localBook: localBook);
    }
    // 先把「本地卡接手这条任务的进度」登记到任务上，再让占位卡让位：本地卡
    // 一出现就带着任务遮罩，中间没有一帧「普通书」。
    manager.reportLanded(taskId, localBookKey);
    // 本机身份（入库行 + 别名 + 合集归属）此刻已齐：占位卡让位，不等整个
    // 任务（进度回填、有声书包）跑完。
    await onLanded?.call((
      bookKey: localBookKey,
      uid: localBook?.uid ?? '',
      created: inserted.contains(localBookKey),
    ));
    return localBookKey;
  }

  /// 导入下载到本地的书包（EPUB / 漫画包 / PDF 原件，按内容嗅探），返回本地入库的
  /// bookKey（可能因同名冲突加后缀而与远端键不同）。标题用远端 raw title——漫画 / PDF 的
  /// 身份键由它派生——而非临时文件名（已把非 ASCII 打成下划线，会漂键）。
  Future<String?> _import(File file, String title) =>
      importer?.call(file) ??
      importSyncedBookFile(
        db: db,
        file: file,
        title: title,
        epubFileName: p.basename(file.path),
      );

  /// 对端的阅读模式 / 漫画阅读器覆盖 / 标签 / 显示名 → 本机。
  Future<void> _adoptBookState(RemoteBookInfo book, String localBookKey) async {
    if (book.format == BookFormat.manga.dbValue) {
      await _adoptMangaState(book, localBookKey);
    }
    // LWW 合并 host 传来的标签时钟 + 移除墓碑（删除/改名跨端传播、防复活）。旧 host
    // 只有 tags 名单 → 合成 addedAt=1 退化为「只增 + 尊重本地移除墓碑」。
    if (book.tagsAddedAt.isNotEmpty ||
        book.tagTombstones.isNotEmpty ||
        book.tags.isNotEmpty) {
      await db.mergeRemoteBookTags(
        localBookKey,
        remoteAddedAt: book.tagsAddedAt.isNotEmpty
            ? book.tagsAddedAt
            : <String, int>{
                for (final String name in book.tags)
                  if (name.isNotEmpty) name: 1,
              },
        remoteTombstones: book.tagTombstones,
      );
    }
    // BUG-1488 / BUG-1502：本地书的显示名只认自定义书名偏好，raw title 来自 EPUB 元
    // 数据；不收养的话对端改的名字在本机永远看不到。
    final String? remoteTitle = book.displayTitle;
    if (remoteTitle != null && remoteTitle.isNotEmpty) {
      await _bestEffort(
        'adoptDisplayTitle',
        () => adoptDisplayTitle(
          bookKey: localBookKey,
          title: remoteTitle,
          updatedAt: book.displayTitleAt,
        ),
      );
    }
  }

  /// 漫画：host 端按本阅读模式作为初始值落地（一次性，之后两端各自记忆）；阅读器覆盖按
  /// 时间戳合并。
  Future<void> _adoptMangaState(
    RemoteBookInfo book,
    String localBookKey,
  ) async {
    if (book.mangaReadingMode != null) {
      await _bestEffort(
        'adoptMangaReadingMode',
        () =>
            (db.update(
                  db.epubBooks,
                )..where(($EpubBooksTable t) => t.bookKey.equals(localBookKey)))
                .write(
                  EpubBooksCompanion(
                    mangaReadingMode: Value<String?>(book.mangaReadingMode),
                  ),
                ),
      );
    }
    if ((book.hasMangaReaderOverrides || book.mangaReaderOverrideDeleted) &&
        book.mangaReaderOverrideUpdatedAt >= 0) {
      await _bestEffort('adoptMangaReaderOverride', () async {
        final String? uid = (await db.getEpubBook(localBookKey))?.uid;
        if (uid == null || uid.isEmpty) return;
        await db.mergeMangaReaderOverride(
          uid,
          overridesJson: book.mangaReaderOverridesJson,
          updatedAt: book.mangaReaderOverrideUpdatedAt,
          deleted: book.mangaReaderOverrideDeleted,
        );
      });
    }
  }

  /// 收养对端状态的一步：失败只记日志，不拖垮已经入库的书。
  Future<void> _bestEffort(String step, Future<void> Function() body) async {
    try {
      await body();
    } catch (e, stack) {
      ErrorLogService.instance.log('RemoteBookDownloader.$step', e, stack);
    }
  }

  /// 把该书在 host 端的**阅读进度**与**有声书播放断点**拉回本地（BUG-813）：整库同步只对
  /// 已在本地的书跑，不在下载时回填的话下到的书「没有阅读记录」。
  ///
  /// 用 host 端真实键拉、写刚落地的本地键（标题派生键可能漂移，BUG-414）。host 的进度
  /// 严格新于本地（或本地没有）才落。
  Future<void> _adoptProgress(
    RemoteBookInfo book,
    RemoteBookClient client,
    String? localBookKey,
  ) async {
    if (localBookKey == null) return;
    await _bestEffort('adoptProgress', () async {
      final RemoteBookProgress remote = await client.remoteBookProgress(
        book.downloadId,
      );
      final String? localUid = await db.resolveEpubBookUid(localBookKey);
      // 章节式漫画没有书级进度。
      if (remote.updatedAtMs <= 0 ||
          localUid == null ||
          !(await db.bookProgressShapeOf(localUid)).hasBookLevel) {
        return;
      }
      await ReaderProgressStore(db).commit(
        AdoptedProgressWrite(
          bookUid: localUid,
          sectionIndex: remote.sectionIndex,
          normCharOffset: remote.normCharOffset,
          charAnchor: remote.charOffset >= 0
              ? ReaderCharAnchor.exact(remote.charOffset)
              : ReaderCharAnchor.none,
          sourceStamp: remote.updatedAtMs,
          guard: const SourceNewer(),
        ),
      );
    });
    // 听书断点只有互联后端端得出（live API）。
    final InterconnectSyncBackend? liveHost = book.hasAudiobook
        ? interconnectHostOf(client)
        : null;
    if (liveHost != null) {
      await backfillRemoteAudiobookPosition(
        client: liveHost,
        database: db,
        remoteKey: book.downloadId,
        localKey: localBookKey,
        logSource: 'RemoteBookDownloader.adoptAudiobookPosition',
      );
    }
  }

  /// 拉该书的有声书包并绑定到本地书 [localBookKey]；对端没有有声书、或来源端不出（云盘）
  /// 时什么也不做。整书下载的最后一段，也是「只补有声书」「重新下载有声书」的任务本体
  /// （跑在 [InterconnectDownloadManager.bookTaskId] 那条任务里）。
  ///
  /// 下载用的远端键 = [RemoteBookInfo.downloadId]（host 真实 `bookKey ?? title`），与正文
  /// 同源；不要按书名重算——重名加后缀或迁移时会算出 host 不存在的键（BUG-414）。
  /// [reuseLocal]：本机这本有声书已有的文件不再传；「重新下载」给 false，整本重取。
  /// 失败抛 [RemoteBookAudiobookException]。
  Future<void> downloadAudiobook(
    RemoteBookInfo book,
    RemoteBookClient client,
    String? localBookKey, {
    void Function(double progress)? onProgress,
    bool fresh = false,
    bool reuseLocal = true,
  }) async {
    if (!book.hasAudiobook || !_servesAudiobook(client)) return;
    final String taskId = InterconnectDownloadManager.bookTaskId(
      book.downloadId,
    );
    final Future<File> Function(String remoteBookKey)? fetch = audiobookFetcher;
    File? downloaded;
    try {
      final File package = downloaded = fetch != null
          ? await fetch(book.downloadId)
          : await remoteBookAudiobookFile(book);
      final SyncAssetPackageService packages = SyncAssetPackageService(db: db);
      // 取消只在装之前认：与登记「正在入库」之间没有 await，不会「答应了取消却照样装」。
      // 增量包缺文件、接着要改下整包的那一次又能取消。
      Future<void> install() async {
        _throwIfCancelled(taskId);
        manager.setCommitting(taskId, true);
        try {
          await _importAudiobook(packages, package, localBookKey);
        } on AudiobookReuseMissingException {
          manager.setCommitting(taskId, false);
          rethrow;
        }
      }

      if (fetch != null) {
        await install();
      } else {
        await fetchRemoteAudiobook(
          client: interconnectHostOf(client)!,
          packages: packages,
          remoteIdentity: book.downloadId,
          localIdentity: localBookKey,
          dest: package,
          install: install,
          // 比例照转；传输层数得出字节就一并报（总量 = 已传 ÷ 比例），后台任务弹层
          // 据此写「144 / 320 MB」。
          onProgress: (double fraction, [int? bytesDone]) {
            onProgress?.call(fraction);
            if (bytesDone == null) return;
            manager.reportBytes(
              taskId,
              bytesDone,
              fraction > 0 ? (bytesDone / fraction).round() : null,
            );
          },
          reuseLocal: reuseLocal,
          fresh: fresh,
          cancelSignal: manager.cancelSignalOf(taskId),
        );
      }
      if (localBookKey != null) {
        await recordRemoteAudiobookPackageDownload(
          db: db,
          client: client,
          key: remoteAudiobookRevisionKeyForBook(localBookKey),
          package: package,
        );
      }
    } on RemoteDownloadCancelled {
      rethrow;
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log(
        'RemoteBookDownloader.downloadAudiobook',
        e,
        stack,
      );
      throw RemoteBookAudiobookException(e);
    } finally {
      manager.setCommitting(taskId, false);
      // 临时音频包用完即删（导入已落盘到 audiobook 根目录，不依赖临时文件）。
      if (downloaded != null && fetch == null) {
        try {
          if (downloaded.existsSync()) downloaded.deleteSync();
        } catch (_) {
          // best-effort temp cleanup
        }
      }
    }
  }

  Future<void> _importAudiobook(
    SyncAssetPackageService packages,
    File package,
    String? localBookKey,
  ) async {
    final Future<void> Function(File package, String? bookKeyOverride)?
    injected = audiobookImporter;
    if (injected != null) return injected(package, localBookKey);
    await packages.importAudioDatabasePackage(
      packageFile: package,
      audioDatabaseRoot: audiobookRoot(),
      bookKeyOverride: localBookKey,
      // 「下载更新」/「重新下载」是用户自己点的：本机这本正在播的话，等新文件整套
      // 就绪再停下、换过去（BUG-6374）。首次下载时本机没有这本，空操作。
      stopPlayback: true,
    );
  }
}

/// 互联下载编排里「把 host 端听书断点拉回本机」的唯一实现（gap-novelmisc-6：整书下载、
/// 补拉有声书、纯 SRT 有声书下载三处共用）。
///
/// 用 host 端真实 key [remoteKey] 拉，写本机进度行 [localKey]（`audiobook_progress`，
/// 与 resume / 播放 / sync sweep 同源）。host 没有记录（updatedAtMs == 0）不写；按 LWW
/// 落地（[AudiobookStateStore.applyPositionIfNewer]：本机已有更新的断点就不盖）；拉取或
/// 落库出错记进 [logSource] 后吞掉——best-effort，绝不阻断主下载。
Future<void> backfillRemoteAudiobookPosition({
  required InterconnectSyncBackend client,
  required FushiDatabase database,
  required String remoteKey,
  required String localKey,
  required String logSource,
}) async {
  try {
    final ({int positionMs, int updatedAtMs}) pos = await client
        .remoteAudiobookPosition(remoteKey);
    if (pos.updatedAtMs <= 0) return;
    await AudiobookStateStore(database).applyPositionIfNewer(
      localKey,
      positionMs: pos.positionMs,
      stampMs: pos.updatedAtMs,
    );
  } catch (e, stack) {
    ErrorLogService.instance.log(logSource, e, stack);
  }
}
