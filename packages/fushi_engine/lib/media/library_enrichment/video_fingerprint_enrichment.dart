/// 视频内容指纹增强：给还没有指纹的本地视频行补算搬家识别用的内容指纹（`video` ×
/// `fingerprint`，表 `video_content_fingerprints`，见 `video_content_fingerprint.dart`）。
///
/// 取代了视频库页 `initState` 里的 `backfillContentFingerprintsOncePerProcess()`（挂在 UI 上：
/// 不打开视频页就不补；服务端根本没有这一步）。指纹必须趁文件还在原处算好，所以 app 与
/// 服务端各自的 worker 都在 `video_books` 落新行后对账入列。
///
/// - 对账 [plan]：能记指纹（[isVideoContentFingerprintCandidate]）、还没有指纹行、还没有
///   作业的行入列；清掉已没有视频行的指纹与作业；起动后第一次对账时请求一轮整文件哈希升级
///   （[VideoContentFullHashUpgrader]，它把采样指纹逐个升级成 `sha256:`，自己合并重复请求）。
/// - 签名 = 视频文件「字节数:修改时刻」（与封面作业同一个 [videoFileSignature]）：文件不在
///   （外接盘没插）或算的期间在变（还在下载）记 `failed`，文件变了自动再试。
/// - 来源扫描新建 / 改指一行时当场记指纹（扫描器里的 `recordVideoContentFingerprint`），作业
///   做的时候发现已有指纹行就直接算完成。
library;

import 'package:drift/drift.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_content_fingerprint.dart';

import 'package:fushi_engine/media/library_enrichment/enrichment_handler.dart';
import 'package:fushi_engine/media/library_enrichment/enrichment_job.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment_queue.dart';
import 'package:fushi_engine/media/library_enrichment/video_cover_enrichment.dart'
    show kVideoFileMissingSignature, videoFileSignature;

/// 指纹计算的形状（[computeVideoContentFingerprint]）；测试注入替身。
typedef VideoFingerprintCompute =
    Future<VideoContentFingerprint?> Function(String path);

/// 见库文档。
final class VideoFingerprintEnrichment implements EnrichmentHandler {
  /// [compute] / [requestFullHashUpgrade] 只给测试注入。
  VideoFingerprintEnrichment(
    this._db, {
    VideoFingerprintCompute? compute,
    void Function()? requestFullHashUpgrade,
  }) : _repo = VideoBookRepository(_db),
       _compute = compute ?? computeVideoContentFingerprint,
       _requestFullHashUpgrade =
           requestFullHashUpgrade ??
           (() => VideoContentFullHashUpgrader.of(_db).request());

  final FushiDatabase _db;
  final VideoBookRepository _repo;
  final VideoFingerprintCompute _compute;
  final void Function() _requestFullHashUpgrade;

  @override
  EnrichmentUnitType get unitType => EnrichmentUnitType.video;

  @override
  EnrichmentJobKind get kind => EnrichmentJobKind.fingerprint;

  @override
  Future<void> plan(LibraryEnrichmentQueue queue) async {
    await _db.pruneOrphanVideoContentFingerprints();
    await queue.pruneOrphans(
      unitType: EnrichmentUnitType.video,
      liveUnitsSql: 'SELECT book_uid FROM video_books',
    );
    // 读模型视图（`VideoBookRow`，第 3 批 H1）：`video_books` 表本身的数据类不带进度投影。
    final List<VideoBookRow> rows = await _db
        .customSelect(
          'SELECT v.* FROM video_book_entries v '
          'WHERE NOT EXISTS (SELECT 1 FROM video_content_fingerprints f '
          'WHERE f.book_uid = v.book_uid) '
          'AND NOT EXISTS (SELECT 1 FROM library_enrichment_jobs j '
          'WHERE j.unit_type = ?1 AND j.job_kind = ?2 '
          'AND j.unit_uid = v.book_uid)',
          variables: <Variable<Object>>[
            Variable<String>(unitType.dbValue),
            Variable<String>(kind.dbValue),
          ],
          readsFrom: <ResultSetImplementation<dynamic, dynamic>>{
            _db.videoBooks,
            _db.videoProgressRecords,
            _db.videoContentFingerprints,
            _db.libraryEnrichmentJobs,
          },
        )
        .asyncMap((QueryRow row) => _db.videoBookEntries.mapFromRow(row))
        .get();
    final List<EnrichmentUnit> units = <EnrichmentUnit>[
      for (final VideoBookRow row in rows)
        if (isVideoContentFingerprintCandidate(row))
          EnrichmentUnit.video(row.bookUid),
    ];
    if (units.isNotEmpty) await queue.enqueueAll(units, kind);
    // 起动后第一次对账时补一轮整文件哈希升级：上一个进程没升级完的采样指纹（关库时被
    // 取消的那一轮）从这里接着算。之后每记下一个采样指纹再各请求一次。
    if (!_upgradeRequestedOnPlan) {
      _upgradeRequestedOnPlan = true;
      _requestFullHashUpgrade();
    }
  }

  bool _upgradeRequestedOnPlan = false;

  /// 只看新行落库（书库行读缓存 [VideoLibraryProjection] 的变化里有新增行；整表重读也算）：
  /// 改指 / 搬家的行由入库当场记指纹，播放进度等行内更新与指纹无关。
  @override
  Stream<void> planTriggers() => VideoLibraryProjection.of(_db)
      .changes()
      .where(
        (VideoLibrarySnapshot snapshot) => snapshot.changedWhere(
          (VideoBookRow? before, VideoBookRow? after) =>
              before == null && after != null,
        ),
      )
      .map((_) {});

  @override
  Stream<void> unblocked() => const Stream<void>.empty();

  @override
  Future<String?> signatureOf(EnrichmentUnit unit) async {
    final VideoBookRow? row = await _repo.getByBookUid(unit.uid);
    if (row == null || !isVideoContentFingerprintCandidate(row)) return null;
    return videoFileSignature(rootRegistry.localPathOrEmpty(row.videoPath!));
  }

  @override
  Future<EnrichmentOutcome> run(
    EnrichmentJob job,
    DatabaseWorkToken token,
  ) async {
    final String bookUid = job.unit.uid;
    final VideoBookRow? row = await _repo.getByBookUid(bookUid);
    if (row == null || !isVideoContentFingerprintCandidate(row)) {
      return const EnrichmentOutcome.done();
    }
    if (await _hasFingerprint(bookUid)) return const EnrichmentOutcome.done();
    final StoredPath stored = row.videoPath!;
    // 解析不了时是逻辑路径文本：签名按「文件不在」记失败。
    final String path = rootRegistry.localPathOrEmpty(stored);
    final String signature = await videoFileSignature(path);
    if (signature == kVideoFileMissingSignature) {
      return const EnrichmentOutcome.failed(
        'file-missing',
        signature: kVideoFileMissingSignature,
      );
    }
    token.throwIfCancelled();
    final VideoContentFingerprint? fingerprint = await token.guard(
      _compute(path),
    );
    if (fingerprint == null) {
      // 读不了，或算的期间文件在变（还在下载 / 被改写）：拿不准就不给证据，等文件变了再算。
      return EnrichmentOutcome.failed(
        'fingerprint-unavailable',
        signature: await videoFileSignature(path),
      );
    }
    // 算的期间行可能被删、被改指：只给还指着同一个文件的行记。
    final VideoBookRow? current = await _repo.getByBookUid(bookUid);
    if (current == null || current.videoPath != stored) {
      return const EnrichmentOutcome.done();
    }
    await recordVideoContentFingerprint(_db, bookUid, fingerprint);
    if (!fingerprint.isFullHash) _requestFullHashUpgrade();
    return const EnrichmentOutcome.done(changed: true);
  }

  Future<bool> _hasFingerprint(String bookUid) async =>
      await (_db.select(
            _db.videoContentFingerprints,
          )..where((_) => _db.videoContentFingerprints.bookUid.equals(bookUid)))
          .getSingleOrNull() !=
      null;
}
