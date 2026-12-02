/// 视频封面增强：给「缺封面的本地视频行」抽一帧当封面（`video` × `cover`）。
///
/// 取代了视频库页的 `_maybeBackfillCovers`（挂在 UI 上，只有打开视频页才补）、会话级失败
/// 账本 `CoverBackfillLedger`（重启即忘），以及服务端扫描循环里逐文件串行的
/// `extractVideoCover`（服务端没有页面可挂）。app 与服务端各自的 worker 都用这一份。
///
/// - 对账 [plan]：封面为空、本地可抽帧（[isLocalFrameExtractableVideoSource]）、还没有作业
///   的行入列；单元已删的作业删掉。`video_books` 一有写入（新行落库、封面被清）就再对账。
///   封面指针还在但文件没了的行由书架列出时发现（`VideoBookRepository.listForShelf`）并入列。
/// - 签名 [signatureOf] = 视频文件的「字节数:修改时刻」（不在 = `missing`）：抽不出帧
///   （无视频流、torrent 还没下完的空洞文件、外接盘没插）记成 `failed` 连同签名，文件
///   变了才再试——不再每轮白烧 ffmpeg。
/// - 封面写入与手选封面、刮削、清理同一套闸门（[VideoScrapeOperationGate] /
///   [VideoCoverMutationGate] / [CoverMetaStore] 的自动抽帧准入），刮削资料清理占着门时
///   作业 [EnrichmentOutcome.blocked]，门一放就接着做。
library;

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/scraper/cover_meta_store.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_cover_extractor.dart';
import 'package:fushi_engine/media/video/video_storage.dart';

import 'enrichment_handler.dart';
import 'enrichment_job.dart';
import 'library_enrichment_queue.dart';

/// 抽帧函数的形状（[extractVideoCover]）；测试注入替身。
typedef VideoCoverEnrichmentExtractor =
    Future<String?> Function({
      required String videoPath,
      required String bookUid,
      required bool diagnosticOnly,
    });

/// 封面目录的取法（默认 [VideoStorage.coversDir]）；测试注入临时目录。
typedef VideoCoversDirectory = Future<Directory> Function();

/// 签名里「文件不在」的值。
const String kVideoCoverMissingSignature = 'missing';

/// 见库文档。
final class VideoCoverEnrichment implements EnrichmentHandler {
  /// [extract] / [coversDirectory] 只给测试注入。
  VideoCoverEnrichment(
    this._db, {
    VideoCoverEnrichmentExtractor? extract,
    VideoCoversDirectory? coversDirectory,
  }) : _repo = VideoBookRepository(_db),
       _extract = extract ?? _extractForBackfill,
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

  @override
  Future<void> plan(LibraryEnrichmentQueue queue) async {
    await queue.pruneOrphans(
      unitType: EnrichmentUnitType.video,
      liveUnitsSql: 'SELECT book_uid FROM video_books',
    );
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT v.book_uid AS uid, v.video_path AS path FROM video_books v '
          "WHERE (v.cover_path IS NULL OR v.cover_path = '') "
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
    final List<EnrichmentUnit> units = <EnrichmentUnit>[
      for (final QueryRow row in rows)
        if (isLocalFrameExtractableVideoSource(row.read<String>('path')))
          EnrichmentUnit.video(row.read<String>('uid')),
    ];
    if (units.isNotEmpty) await queue.enqueueAll(units, kind);
  }

  @override
  Stream<void> planTriggers() =>
      _db.tableUpdates(TableUpdateQuery.onTable(_db.videoBooks)).map((_) {});

  @override
  Stream<void> unblocked() => VideoScrapeOperationGate.maintenanceEnded;

  @override
  Future<String?> signatureOf(EnrichmentUnit unit) async {
    final VideoBookRow? row = await _repo.getByBookUid(unit.uid);
    if (row == null || !isLocalFrameExtractableVideoSource(row.videoPath)) {
      return null;
    }
    return videoFileSignature(row.videoPath);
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
    final String path = row.videoPath;
    if (!isLocalFrameExtractableVideoSource(path)) {
      return const EnrichmentOutcome.done(); // 空 / 流 URL / 播放列表清单：无本地帧可抽。
    }
    // 文件不在磁盘上（外接盘没挂、已被移走）：抽不出帧，而下面的抽帧整个 ffmpeg 子进程
    // 期间都占着进程级封面写锁（VideoCoverMutationGate），白等一个必然失败的抽帧会把同期
    // 的删除、手选封面、刮削一起堵在后面。判据必须在进闸门之前。
    final String signature = await videoFileSignature(path);
    if (signature == kVideoCoverMissingSignature) {
      return const EnrichmentOutcome.failed(
        'file-missing',
        signature: kVideoCoverMissingSignature,
      );
    }
    token.throwIfCancelled();
    return VideoCoverMutationGate.runExclusive<EnrichmentOutcome>(() async {
      // 读行与真正拿到封面写锁之间，路径自愈、刮削或手选封面都可能已经提交。临界区内
      // 重读当前行：已有可用封面就不再拿旧快照覆盖；视频路径变了，这一行的 `video_books`
      // 写入会触发对账重新入列，本条作废。
      final VideoBookRow? current = await _repo.getByBookUid(bookUid);
      if (current == null || current.videoPath != path) {
        return const EnrichmentOutcome.done();
      }
      if (await _hasUsableCover(current.coverPath)) {
        return const EnrichmentOutcome.done();
      }
      final CoverMetaStore? coverMetaStore = await _admitAutoFrame(bookUid);
      if (coverMetaStore == null) return const EnrichmentOutcome.done();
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
          signature: await videoFileSignature(path),
        );
      }
      await _repo.updateCover(bookUid, extracted);
      if (!await _commitAutoFrame(coverMetaStore, bookUid)) {
        return EnrichmentOutcome.failed(
          'provenance-commit-failed',
          signature: signature,
        );
      }
      return const EnrichmentOutcome.done(changed: true);
    });
  }

  static Future<bool> _hasUsableCover(String? cover) async =>
      cover != null && cover.isNotEmpty && await File(cover).exists();

  /// 自动抽帧的封面来源准入（用户手选 / 刮削来的封面不被自动帧覆盖）。
  Future<CoverMetaStore?> _admitAutoFrame(String bookUid) async {
    try {
      final CoverMetaStore store = CoverMetaStore(await _coversDirectory());
      return await store.allowsAutoFrameWrite(bookUid) ? store : null;
    } on Exception catch (error, stack) {
      engineLog.log('VideoCoverEnrichment.admit', error, stack);
      return null;
    }
  }

  Future<bool> _commitAutoFrame(CoverMetaStore store, String bookUid) async {
    try {
      final bool committed = await store.markAutoFrameAfterWrite(bookUid);
      if (!committed) {
        engineLog.logDiagnostic(
          'VideoCoverEnrichment',
          'cover provenance changed during automatic write: $bookUid',
        );
      }
      return committed;
    } on Exception catch (error, stack) {
      // 旧 autoScraped / cleanupPending 标记保持不变，下一次全量清理仍会把这张自动生成物
      // 当作可重建资产收走；不能把元数据提交失败伪装成受保护成功。
      engineLog.log('VideoCoverEnrichment.commit', error, stack);
      return false;
    }
  }
}

/// 视频文件的签名「字节数:修改时刻毫秒」；文件不在返回 [kVideoCoverMissingSignature]。
/// 读不了（权限、盘掉线中途）也按不在算：之后文件可读了签名自然变化。
Future<String> videoFileSignature(String path) async {
  try {
    final FileStat stat = await File(path).stat();
    if (stat.type != FileSystemEntityType.file) {
      return kVideoCoverMissingSignature;
    }
    return '${stat.size}:${stat.modified.millisecondsSinceEpoch}';
  } on FileSystemException {
    return kVideoCoverMissingSignature;
  }
}
