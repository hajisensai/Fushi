/// 下载管线宿主钩子（[VideoDownloadPipelineHooks]）的**测试夹具**：三个包的测试共用。
///
/// 生产装配只有逐项明说的主构造器（`DownloadRuntimeAssembly.pipelineHooks`）；测试只关心
/// 其中几样，这里按「只给用得到的」补齐其余——没给的记成 `测试没装` 的槽位。这个便利形状
/// 只存在于测试目录，`lib` 里没有对应的入口。
library;

import 'package:fushi_engine/media/video/library/video_download_job_records.dart';
import 'package:fushi_engine/foundation/host_slot.dart';
import 'package:fushi_engine/media/video/disc/disc_library_import.dart'
    show DiscCollectionReadyHook;
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/updates/update_feed_port.dart';

const String _kNotWired = '测试没装';

HostSlot<T> _slot<T extends Object>(T? value) =>
    value == null ? HostNotApplicable<T>(_kNotWired) : HostProvided<T>(value);

/// 只接给出的那几项，其余记成「测试没装」。
VideoDownloadPipelineHooks testPipelineHooks({
  DownloadEmbeddedCheckpoint? embeddedCheckpoint,
  DownloadOnlyCompletedHandler? downloadOnlyCompleted,
  UpdateFeedPublisher? updateFeed,
  DiscCollectionReadyHook? discArtwork,
  DownloadReleaseAudioHandOff? releaseAudio,
  DownloadReleaseCompanionsRelocated? releaseCompanionsRelocated,
}) => VideoDownloadPipelineHooks(
  embeddedCheckpoint: _slot(embeddedCheckpoint),
  downloadOnlyCompleted: _slot(downloadOnlyCompleted),
  updateFeed: _slot(updateFeed),
  discArtwork: _slot(discArtwork),
  releaseAudio: _slot(releaseAudio),
  releaseCompanionsRelocated: _slot(releaseCompanionsRelocated),
);
