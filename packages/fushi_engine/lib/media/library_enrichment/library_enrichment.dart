/// 入库后增强队列（设计 `docs/specs/2026-12-01-batch3-single-migration.md` §3.4）的入口：
/// 作业表的读写口、worker、各类增强的实现，以及宿主共用的 handler 清单。
library;

import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/media/library_enrichment/enrichment_handler.dart';
import 'package:fushi_engine/media/library_enrichment/enrichment_job.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment_queue.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment_worker.dart';
import 'package:fushi_engine/media/library_enrichment/video_cover_enrichment.dart';
import 'package:fushi_engine/media/library_enrichment/video_fingerprint_enrichment.dart';

export 'package:fushi_engine/media/library_enrichment/enrichment_handler.dart';
export 'package:fushi_engine/media/library_enrichment/enrichment_job.dart';
export 'package:fushi_engine/media/library_enrichment/library_enrichment_queue.dart';
export 'package:fushi_engine/media/library_enrichment/library_enrichment_worker.dart';
export 'package:fushi_engine/media/library_enrichment/video_cover_enrichment.dart';
export 'package:fushi_engine/media/library_enrichment/video_fingerprint_enrichment.dart';

/// 宿主的 worker 消费哪些增强——app 与服务端共用这一份清单，新增一类增强只加在这里。
List<EnrichmentHandler> libraryEnrichmentHandlers(FushiDatabase db) =>
    <EnrichmentHandler>[
      VideoCoverEnrichment(db),
      VideoFingerprintEnrichment(db),
    ];

/// 用户显式「重新获取」的唯一入口：把失败的增强作业放回 `pending`（可按单元类型 / 种类
/// 收窄），宿主的 worker 随作业表写入醒来接着做。返回放回的条数。登记成库上的后台工作。
///
/// 谁算「显式」由宿主定：app 是视频页下拉刷新；服务端是用户发起的扫描（`fushi_server scan`、
/// WebUI / admin API 的「扫描」），`serve` 起动时的自动扫描不算——失败要跨重启记住。
Future<int> retryFailedLibraryEnrichment(
  FushiDatabase db, {
  EnrichmentUnitType? unitType,
  EnrichmentJobKind? kind,
}) => db.runBackgroundWork<int>(
  'libraryEnrichment.retryFailed',
  (_) => LibraryEnrichmentQueue(db).retryFailed(unitType: unitType, kind: kind),
);

/// 建一个消费 [libraryEnrichmentHandlers] 的 worker（[workerId] 标明宿主，写进
/// `claimed_by`）。建好后由宿主 `start()`、随库关闭 `stop()`。
LibraryEnrichmentWorker createLibraryEnrichmentWorker(
  FushiDatabase db, {
  required String workerId,
}) => LibraryEnrichmentWorker(
  db,
  handlers: libraryEnrichmentHandlers(db),
  workerId: workerId,
);
