import 'dart:io';

import 'package:fushi/src/media/torrent/video_download_legacy_importer.dart';
import 'package:fushi/src/models/download_center.dart';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/restricted/downloads_feature.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

/// 装配下载中心。
void installDownloadsFeature() =>
    downloadsFeature.install(const _DownloadsFeature());

final class _DownloadsFeature implements DownloadsFeature {
  const _DownloadsFeature();

  @override
  DownloadCenter createDownloadCenter(DownloadCenterContext context) =>
      DownloadCenterHost(context);

  @override
  HostStep legacyDownloadImportStep({
    required FushiDatabase database,
    required DownloadCenter downloadCenter,
    required Directory animeDownloadsDirectory,
  }) => VideoDownloadLegacyImportStep(
    baseDirectory: animeDownloadsDirectory,
    resolveBackend: () => downloadCenter.full.legacyDownloadBackend(database),
    resolveSubscriptionTargetSourceId:
        DownloadCenterHost.legacySubscriptionTargetSourceId,
    onIssue: (LegacyImportIssue issue) => ErrorLogService.instance.log(
      'AppModel.videoDownloadLegacyImport.${issue.kind.name}',
      '${issue.fileName}: ${issue.message}',
      StackTrace.current,
    ),
  );
}
