import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/sync/torrent_engine/host_torrent_engine_routes.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_module.dart';
import 'package:fushi_engine/sync/optional_host_modules.dart';
import 'package:fushi_engine/sync/downloads/host_download_routes.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/torrent/torznab_client.dart';
import 'package:fushi_engine/media/torrent/torrent_fast_resume.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi/src/settings/settings_schema_downloads.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/restricted/downloads_ui_feature.dart';
import 'package:fushi/src/restricted/downloads_ops_feature.dart';
import 'package:fushi/src/platform/widget_progress.dart';
import 'package:fushi/src/pages/implementations/video_download_resource_settings_section.dart';
import 'package:fushi/src/pages/implementations/video_download_jobs_panel.dart';
import 'package:fushi/src/pages/implementations/video_discovery_page.dart';
import 'package:fushi/src/pages/implementations/video_discovery_detail_page.dart';
import 'package:fushi/src/pages/implementations/manual_download_task_dialog.dart';
import 'package:fushi/src/pages/implementations/download_backend_setup_dialog.dart';
import 'package:fushi/src/pages/implementations/browse_page.dart';
import 'package:fushi/src/pages/implementations/browse_navigation.dart';
import 'package:fushi/src/pages/implementations/anime_download_dialog.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart';
import 'package:fushi/src/ops/ctl_settings_body_downloads.dart';
import 'package:fushi/src/ops/ctl_settings_body_download_resources.dart';
import 'package:fushi/src/ops/ctl_download_subscription_routes.dart';
import 'package:fushi/src/ops/ctl_download_job_routes.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/video/anilist_client.dart';
import 'package:fushi/src/media/downloads/widget_download_live_state.dart';
import 'package:fushi/src/media/downloads/video_discovery_download_flows.dart';
import 'package:fushi/src/media/downloads/torrent_download_actions.dart';
import 'package:fushi/src/media/downloads/download_preferences.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/media/download_tasks/download_start_result.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:flutter/widgets.dart';
import 'package:fushi/src/media/torrent/video_download_legacy_importer.dart';
import 'package:fushi/src/models/download_center.dart';
import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/restricted/downloads_feature.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';

/// 装配下载中心。
void installDownloadsFeature() {
  downloadsFeature.install(const _DownloadsFeature());
  downloadsUiFeature.install(const _DownloadsUiFeature());
  downloadsOpsFeature.install(const _DownloadsOpsFeature());
}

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

  @override
  Future<Map<String, WidgetDownloadLiveState>> liveDownloadStates(
    DownloadCenter downloadCenter,
    List<VideoDownloadJobRow> jobs,
  ) async {
    final VideoDownloadPipelineService? pipeline =
        downloadCenter.full.videoDownloadPipelineService;
    if (pipeline == null) return const <String, WidgetDownloadLiveState>{};
    return <String, WidgetDownloadLiveState>{
      for (final MapEntry<String, TorrentSnapshot> entry
          in (await pipeline.loadTaskSnapshots(jobs)).entries)
        entry.key: widgetDownloadLiveStateOf(entry.value),
    };
  }

  @override
  Future<DataRootPathRebase> rebaseTorrentFastResume(
    String directory,
    String Function(String savePath) rebase, {
    Future<void> Function(File file, Uint8List originalBytes)? beforeWrite,
  }) => rebaseFastResumeDirectory(directory, rebase, beforeWrite: beforeWrite);

  @override
  DownloadHostModules hostModules(DownloadCenter downloadCenter) => (
    downloads: () =>
        HostDownloadsInterconnectModule(downloadCenter.full.appDownloadHost),
    subscriptions: () => HostSubscriptionsInterconnectModule(
      downloadCenter.full.appDownloadHost.subscriptions,
    ),
    torrentEngine: () =>
        (PairedPeerIdsByCredentialFingerprint pairedPeerIds) =>
            HostTorrentEngineInterconnectModule(
              downloadCenter.full.appPeerTorrentEngine,
              pairedPeerIdsByCredentialFingerprint: pairedPeerIds,
            ),
  );
}

final class _DownloadsOpsFeature implements DownloadsOpsFeature {
  const _DownloadsOpsFeature();

  @override
  List<FushiOp> ops(OpContext context) => <FushiOp>[
    ...buildDownloadJobOps(context),
    ...buildDownloadSubscriptionOps(context),
  ];

  @override
  List<CtlBodyPage> settingsBodyPages() => buildCtlDownloadsBodyPages();

  @override
  List<CtlBodyPage> resourceSettingsBodyPages() =>
      buildCtlDownloadResourceBodyPages();
}

final class _DownloadsUiFeature implements DownloadsUiFeature {
  const _DownloadsUiFeature();

  @override
  Widget browsePage({
    required BrowseNavigationRequest? navigationRequest,
    required VideoDiscoveryController videoDiscoveryController,
    required VideoDiscoveryActions videoDiscoveryActions,
  }) => BrowsePage(
    navigationRequest: navigationRequest,
    videoDiscoveryController: videoDiscoveryController,
    videoDiscoveryActions: videoDiscoveryActions,
  );

  @override
  Future<void> showManualTaskDialog({
    required BuildContext context,
    required AppModel appModel,
    List<String> torrentPaths = const <String>[],
    DiscoveryMediaKind? initialDiscoveryKind,
    String? initialMagnet,
    String? initialTitle,
  }) => showManualDownloadTaskDialog(
    context: context,
    appModel: appModel,
    torrentPaths: torrentPaths,
    initialDiscoveryKind: initialDiscoveryKind,
    initialMagnet: initialMagnet,
    initialTitle: initialTitle,
  );

  @override
  Widget animeDownloadDialog({
    String? initialSearchQuery,
    AniListMedia? initialMedia,
    int? initialEpisode,
  }) => AnimeDownloadDialog(
    initialSearchQuery: initialSearchQuery,
    initialMedia: initialMedia,
    initialEpisode: initialEpisode,
  );

  @override
  Future<bool> promptBackendSetup({
    required BuildContext context,
    required AppModel appModel,
  }) => promptDownloadBackendSetup(context: context, appModel: appModel);

  @override
  DownloadTaskEntry jobTaskEntry(
    VideoDownloadJobRow job, {
    required WidgetBuilder builder,
  }) => videoDownloadJobTaskEntry(job, builder: builder);

  @override
  Future<DownloadStartResult> startTorrentItem({
    required BuildContext context,
    required AppModel appModel,
    required DiscoveryResourceItem item,
  }) => startTorrentItemDownload(
    context: context,
    appModel: appModel,
    item: item,
  );

  @override
  VideoDiscoveryDownloadFlows videoDiscoveryFlows(
    VideoDiscoveryDownloadPorts ports,
  ) => AppVideoDiscoveryDownloadFlows(ports);

  @override
  SettingsDestination settingsDestination() => buildDownloadsDestination();

  @override
  String indexersStatus(SettingsContext context) {
    final List<TorznabIndexerConfig> configs =
        context.appModel.prefsRepo.videoResourceTorznabConfigs;
    if (configs.isEmpty) return t.settings_service_not_configured;
    return configs.any((TorznabIndexerConfig config) => config.enabled)
        ? t.settings_service_configured
        : t.settings_service_disabled;
  }

  @override
  Widget indexersSettings(SettingsContext context) =>
      const VideoDownloadResourceSettingsSection(
        scope: VideoDownloadResourceScope.torznab,
      );
}
