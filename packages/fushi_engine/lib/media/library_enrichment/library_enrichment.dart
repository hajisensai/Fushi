/// 入库后增强队列（设计 `docs/specs/2026-12-01-batch3-single-migration.md` §3.4）的入口：
/// 作业表的读写口、worker、各类增强的实现，以及宿主共用的 handler 清单。
library;

import 'package:fushi_core/fushi_core.dart';

import 'enrichment_handler.dart';
import 'library_enrichment_worker.dart';
import 'video_cover_enrichment.dart';
import 'video_fingerprint_enrichment.dart';

export 'enrichment_handler.dart';
export 'enrichment_job.dart';
export 'library_enrichment_queue.dart';
export 'library_enrichment_worker.dart';
export 'video_cover_enrichment.dart';
export 'video_fingerprint_enrichment.dart';

/// 宿主的 worker 消费哪些增强——app 与服务端共用这一份清单，新增一类增强只加在这里。
List<EnrichmentHandler> libraryEnrichmentHandlers(FushiDatabase db) =>
    <EnrichmentHandler>[
      VideoCoverEnrichment(db),
      VideoFingerprintEnrichment(db),
    ];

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
