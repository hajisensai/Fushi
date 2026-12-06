/// 视频封面增强：给「缺封面的本地视频行」抽一帧当封面（`video` × `cover`）。
///
/// 取代了视频库页的 `_maybeBackfillCovers`（挂在 UI 上，只有打开视频页才补）、会话级失败
/// 账本 `CoverBackfillLedger`（重启即忘），以及服务端扫描循环里逐文件串行的
/// `extractVideoCover`（服务端没有页面可挂）。app 与服务端各自的 worker 都用这一份。
///
/// - 对账 [plan]：「封面不可用」的本地可抽帧（[isLocalFrameExtractableVideoSource]）行、
///   还没有作业的入列；单元已删的作业删掉。封面不可用 = 指针为空（每次对账都查，
///   书库行新增 / 删除 / 换封面指针或视频路径就再对账），或指针非空而文件不在（起动后
///   第一次对账查整库，之后查封面指针维护报来的行，[VideoShelfCoverSignals]）。
/// - 签名 [signatureOf] = 视频文件的「字节数:修改时刻」（不在 = `missing`）+ 封面来源：
///   抽不出帧（无视频流、torrent 还没下完的空洞文件、外接盘没插）或封面来源受保护（用户
///   手选 / 刮削）记成 `failed` 连同签名，文件或来源变了才再试——不再每轮白烧 ffmpeg，
///   也不再每次列书架白跑一轮。
/// - 封面写入与手选封面、刮削、清理同一套闸门（[VideoScrapeOperationGate] /
///   [VideoCoverMutationGate] / [CoverMetaStore] 的自动抽帧准入），刮削资料清理占着门时
///   作业 [EnrichmentOutcome.blocked]，门一放就接着做。
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/video/library/auto_frame_cover_write.dart'
    show commitAutoFrameCoverWrite;
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/scraper/scraper_types.dart'
    show CoverMeta;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart';
import 'package:fushi_engine/media/video/video_storage.dart';
import 'package:meta/meta.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/library_enrichment/enrichment_handler.dart';
import 'package:fushi_engine/media/library_enrichment/enrichment_job.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment_queue.dart';

/// 抽帧函数的形状（[extractVideoCover]）；测试注入替身。
typedef VideoCoverEnrichmentExtractor =
    Future<String?> Function({
      required String videoPath,
      required String bookUid,
      required bool diagnosticOnly,
    });

/// 封面目录的取法（默认 [VideoStorage.coversDir]）；测试注入临时目录。
typedef VideoCoversDirectory = Future<Directory> Function();

/// 测试替身：非 null 时，没显式注入抽帧函数的 [VideoCoverEnrichment]（宿主经
/// `libraryEnrichmentHandlers` 建的那些）用它代替 [extractVideoCover]——宿主装配层的用例
/// （服务端 `scan` 走真 runtime）借它在没有 ffmpeg 的机器上验证接线。只有测试写它。
@visibleForTesting
VideoCoverEnrichmentExtractor? debugVideoCoverEnrichmentExtractor;

/// 签名里「文件不在」的值。
const String kVideoFileMissingSignature = 'missing';

/// 见库文档。
final class VideoCoverEnrichment implements EnrichmentHandler {
  /// [extract] / [coversDirectory] 只给测试注入。
  VideoCoverEnrichment(
    this._db, {
    VideoCoverEnrichmentExtractor? extract,
    VideoCoversDirectory? coversDirectory,
  }) : _repo = VideoBookRepository(_db),
       _extract =
           extract ?? debugVideoCoverEnrichmentExtractor ?? _extractForBackfill,
       _coversDirectory = coversDirectory ?? VideoStorage.coversDir;

  final FushiDatabase _db;
  final VideoBookRepository _repo;
  final VideoCoverEnrichmentExtractor _extract;
  final VideoCoversDirectory _coversDirectory;

  static Future<String?> _extractForBackfill({
    required String videoPath,
    required String bookUid,
    required bool diagnosticOnly,
  }) => extractVideoCover(
    videoPath: videoPath,
    bookUid: bookUid,
    diagnosticOnly: diagnosticOnly,
  );

  @override
  EnrichmentUnitType get unitType => EnrichmentUnitType.video;

  @override
  EnrichmentJobKind get kind => EnrichmentJobKind.cover;

  /// 下一次 [plan] 要不要对整库做一遍「封面指针在、文件不在」的对账：每个 handler（随
  /// worker 按库会话新建）第一次对账时做一次。
  bool _fullCoverAuditPending = true;

  /// 书架报来的不可用封面（[VideoShelfCoverSignals]），等下一次 [plan] 只对这几行对账。
  final Set<String> _reportedUnusableCovers = <String>{};

  @override
  Future<void> plan(LibraryEnrichmentQueue queue) async {
    await queue.pruneOrphans(
      unitType: EnrichmentUnitType.video,
      liveUnitsSql: 'SELECT book_uid FROM video_books',
    );
    final List<QueryRow> rows = await _rowsWithoutJob(
      "(v.cover_path IS NULL OR v.cover_path = '')",
    );
    final List<EnrichmentUnit> units = <EnrichmentUnit>[
      for (final QueryRow row in rows)
        if (isLocalFrameExtractableStoredVideo(_videoPathOf(row)))
          EnrichmentUnit.video(row.read<String>('uid')),
    ];
    if (units.isNotEmpty) await queue.enqueueAll(units, kind);
    await _auditUnusableCovers(queue);
  }

  /// 「封面不可用」的另一半：指针非空、文件却不在（封面目录被清、数据根迁移留下的旧
  /// 绝对路径、外部封面被删）。存在性全走 async，封面目录列一次成集合；目录外的封面才
  /// 逐个问文件系统。起动后第一次对账查整库，之后只查书架报来的行——每次 `video_books`
  /// 写入（播放进度也算）都 stat 整库太贵。
  ///
  /// 封面目录里有同名文件的行不算缺：那是指针过期，由书库封面指针维护自愈
  /// （`VideoLibraryMaintenance.repairMovedCoverPaths`）。准入（来源受保护的不抽）不在这里判，在作业里
  /// 判并记成终态 `failed`，签名里带着来源，来源变了才再试。
  Future<void> _auditUnusableCovers(LibraryEnrichmentQueue queue) async {
    final bool full = _fullCoverAuditPending;
    if (!full && _reportedUnusableCovers.isEmpty) return;
    // 对账中途抛了（库忙、读不了封面目录）就留着标记，下一次对账再做。
    final Set<String> reported = Set<String>.of(_reportedUnusableCovers);
    final List<QueryRow> rows = await _rowsWithoutJob(
      "v.cover_path IS NOT NULL AND v.cover_path != ''",
    );
    final Directory coversDir = await _coversDirectory();
    final Set<String>? names = await _fileNamesIn(coversDir);
    final List<EnrichmentUnit> units = <EnrichmentUnit>[];
    for (final QueryRow row in rows) {
      final String uid = row.read<String>('uid');
      if (!full && !reported.contains(uid)) continue;
      if (!isLocalFrameExtractableStoredVideo(_videoPathOf(row))) continue;
      final StoredPath? storedCover = _coverPathOf(row);
      if (storedCover == null) continue;
      final String cover = rootRegistry.localPathOrEmpty(storedCover);
      final bool usable;
      if (names != null && names.contains(p.basename(cover))) {
        usable = true;
      } else if (names != null && p.equals(p.dirname(cover), coversDir.path)) {
        usable = false;
      } else {
        usable = await File(cover).exists();
      }
      if (!usable) units.add(EnrichmentUnit.video(uid));
    }
    if (units.isNotEmpty) await queue.enqueueAll(units, kind);
    if (full) _fullCoverAuditPending = false;
    _reportedUnusableCovers.removeAll(reported);
  }

  /// [_rowsWithoutJob] 一行的 `video_path`：裸 SQL 读出的是库内形态，经本列的转换器还原。
  static StoredPath? _videoPathOf(QueryRow row) =>
      $VideoBooksTable.$convertervideoPath.fromSql(row.read<String>('path'));

  /// [_rowsWithoutJob] 一行的 `cover_path`（同上）。
  static StoredPath? _coverPathOf(QueryRow row) =>
      $VideoBooksTable.$convertercoverPathn.fromSql(row.read<String?>('cover'));

  /// 还没有本类作业、且满足 [where]（对 `video_books v` 的条件）的行：`uid` / `path` / `cover`。
  Future<List<QueryRow>> _rowsWithoutJob(String where) => _db
      .customSelect(
        'SELECT v.book_uid AS uid, v.video_path AS path, '
        'v.cover_path AS cover FROM video_books v '
        'WHERE $where '
        'AND NOT EXISTS (SELECT 1 FROM library_enrichment_jobs j '
        'WHERE j.unit_type = ?1 AND j.job_kind = ?2 '
        'AND j.unit_uid = v.book_uid)',
        variables: <Variable<Object>>[
          Variable<String>(unitType.dbValue),
          Variable<String>(kind.dbValue),
        ],
        readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
          _db.videoBooks,
          _db.libraryEnrichmentJobs,
        },
      )
      .get();

  /// [dir] 下的文件名集合；目录不在为空集，列不了（权限、盘掉线）为 null（调用方逐个 stat）。
  static Future<Set<String>?> _fileNamesIn(Directory dir) async {
    try {
      if (!await dir.exists()) return <String>{};
      return <String>{
        await for (final FileSystemEntity entity in dir.list(
          followLinks: false,
        ))
          if (entity is File) p.basename(entity.path),
      };
    } on FileSystemException catch (error, stack) {
      engineLog.log('VideoCoverEnrichment.listCovers', error, stack);
      return null;
    }
  }

  /// 书库行新增 / 删除、或封面指针 / 视频路径变了就对账（书库行读缓存
  /// [VideoLibraryProjection] 的变化；播放每秒一次的断点写入不对账）；封面指针维护报来
  /// 不可用封面时也对账（只查那几行）。
  @override
  Stream<void> planTriggers() {
    final List<StreamSubscription<void>> subscriptions =
        <StreamSubscription<void>>[];
    late final StreamController<void> merged;
    merged = StreamController<void>(
      onListen: () {
        subscriptions
          ..add(
            VideoLibraryProjection.of(_db)
                .changes()
                .where(
                  (VideoLibrarySnapshot snapshot) =>
                      snapshot.changedWhere(_coverInputsDiffer),
                )
                .listen((_) => merged.add(null)),
          )
          ..add(
            VideoShelfCoverSignals.unusableCovers(_db).listen((
              Set<String> uids,
            ) {
              _reportedUnusableCovers.addAll(uids);
              merged.add(null);
            }),
          );
      },
      onCancel: () async {
        for (final StreamSubscription<void> sub in subscriptions) {
          await sub.cancel();
        }
        subscriptions.clear();
      },
    );
    return merged.stream;
  }

  /// 对账的输入变了：行新增 / 删除，或封面指针、视频路径换了。
  static bool _coverInputsDiffer(VideoBookRow? before, VideoBookRow? after) =>
      before == null ||
      after == null ||
      before.coverPath != after.coverPath ||
      before.videoPath != after.videoPath;

  @override
  Stream<void> unblocked() => VideoScrapeOperationGate.maintenanceEnded;

  @override
  Future<String?> signatureOf(EnrichmentUnit unit) async {
    final VideoBookRow? row = await _repo.getByBookUid(unit.uid);
    if (row == null || !isLocalFrameExtractableStoredVideo(row.videoPath)) {
      return null;
    }
    return _signature(
      unit.uid,
      await videoFileSignature(rootRegistry.localPathOrEmpty(row.videoPath!)),
    );
  }

  /// 作业的输入签名 = 视频文件签名 + 封面来源（[CoverMetaStore] 记的 origin，没有记录为
  /// `none`）：文件换了，或封面来源变了（用户清掉手选封面、刮削资料被清理），失败的作业
  /// 才会被复查放回 `pending`。
  Future<String> _signature(String bookUid, String fileSignature) async {
    final CoverMeta? meta = await CoverMetaStore(
      await _coversDirectory(),
    ).get(bookUid);
    return '$fileSignature|${meta?.origin.name ?? 'none'}';
  }

  @override
  Future<EnrichmentOutcome> run(
    EnrichmentJob job,
    DatabaseWorkToken token,
  ) async {
    // 自动抽帧是可重建的增强：刮削资料清理（maintenance）入场时不能在它的隔离窗口里
    // 重建同名 `<uid>.jpg`，否则新帧或稍后的 coverPath 会被旧快照误清。
    final VideoScrapeOperationLease? lease =
        VideoScrapeOperationGate.tryEnterOperation();
    if (lease == null) return const EnrichmentOutcome.blocked();
    try {
      return await _run(job.unit.uid, token);
    } finally {
      lease.release();
    }
  }

  Future<EnrichmentOutcome> _run(
    String bookUid,
    DatabaseWorkToken token,
  ) async {
    final VideoBookRow? row = await _repo.getByBookUid(bookUid);
    if (row == null) return const EnrichmentOutcome.done();
    // 全部 async：视频 / 封面常在网络盘上，同步 stat 会冻结同 isolate 的界面与互联
    // host（BUG-3756）。
    if (await _hasUsableCover(row.coverPath)) {
      return const EnrichmentOutcome.done();
    }
    final StoredPath? stored = row.videoPath;
    if (!isLocalFrameExtractableStoredVideo(stored)) {
      return const EnrichmentOutcome.done(); // 空 / 流 URL / 播放列表清单：无本地帧可抽。
    }
    // 解析不了（盘没挂、宿主没有该根）时是逻辑路径文本，下面的签名按「文件不在」记失败。
    final String path = rootRegistry.localPathOrEmpty(stored!);
    // 文件不在磁盘上（外接盘没挂、已被移走）：抽不出帧，而下面的抽帧整个 ffmpeg 子进程
    // 期间都占着进程级封面写锁（VideoCoverMutationGate），白等一个必然失败的抽帧会把同期
    // 的删除、手选封面、刮削一起堵在后面。判据必须在进闸门之前。
    final String fileSignature = await videoFileSignature(path);
    final String signature = await _signature(bookUid, fileSignature);
    if (fileSignature == kVideoFileMissingSignature) {
      return EnrichmentOutcome.failed('file-missing', signature: signature);
    }
    token.throwIfCancelled();
    return VideoCoverMutationGate.runExclusive<EnrichmentOutcome>(() async {
      // 读行与真正拿到封面写锁之间，路径自愈、刮削或手选封面都可能已经提交。临界区内
      // 重读当前行：已有可用封面就不再拿旧快照覆盖；视频路径变了，这一行的 `video_books`
      // 写入会触发对账重新入列，本条作废。
      final VideoBookRow? current = await _repo.getByBookUid(bookUid);
      if (current == null || current.videoPath != stored) {
        return const EnrichmentOutcome.done();
      }
      if (await _hasUsableCover(current.coverPath)) {
        return const EnrichmentOutcome.done();
      }
      // 来源受保护（用户手选 / 刮削 / sidecar / 清理窗口）的封面不被自动帧覆盖：记成终态
      // `failed`，签名里带着来源，来源不变就不再入列重试（否则每次列书架都白跑一轮）。
      final CoverMetaStore coverMetaStore = CoverMetaStore(
        await _coversDirectory(),
      );
      if (!await coverMetaStore.allowsAutoFrameWrite(bookUid)) {
        // 准入刚在写锁内重读过来源（缓存已是最新）：签名按此刻的来源重算，复查时才对得上。
        return EnrichmentOutcome.failed(
          'protected-origin',
          signature: await _signature(bookUid, fileSignature),
        );
      }
      // BUG-1867：这是 best-effort 后台产线，「这文件给不出封面」（无视频流的 BDMV 音轨
      // m2ts、seek 落在空洞区、torrent 还没下完）是预期内的结果，不是出错——书架显示
      // 占位图本身就是反馈。降级后抽帧失败不计入错误计数，转入日志页的诊断分节。
      final String? extracted = await _extract(
        videoPath: path,
        bookUid: bookUid,
        diagnosticOnly: true,
      );
      if (extracted == null) {
        return EnrichmentOutcome.failed(
          'extract-failed',
          signature: await _signature(bookUid, await videoFileSignature(path)),
        );
      }
      await _repo.updateCover(bookUid, rootRegistry.toStored(extracted));
      if (!await commitAutoFrameCoverWrite(coverMetaStore, bookUid)) {
        return EnrichmentOutcome.failed(
          'provenance-commit-failed',
          signature: signature,
        );
      }
      return const EnrichmentOutcome.done(changed: true);
    });
  }

  static Future<bool> _hasUsableCover(StoredPath? cover) async =>
      cover != null &&
      await File(rootRegistry.localPathOrEmpty(cover)).exists();
}

/// 视频文件的签名「字节数:修改时刻毫秒」；文件不在返回 [kVideoFileMissingSignature]。
/// 读不了（权限、盘掉线中途）也按不在算：之后文件可读了签名自然变化。
Future<String> videoFileSignature(String path) async {
  try {
    final FileStat stat = await File(path).stat();
    if (stat.type != FileSystemEntityType.file) {
      return kVideoFileMissingSignature;
    }
    return '${stat.size}:${stat.modified.millisecondsSinceEpoch}';
  } on FileSystemException {
    return kVideoFileMissingSignature;
  }
}
