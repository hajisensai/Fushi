import 'package:flutter/widgets.dart';
import 'package:fushi/src/media/download_tasks/download_start_result.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/media/video/anilist_client.dart';
import 'package:fushi/src/media/video/discovery/video_work_acquisition_controller.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/browse_navigation.dart';
import 'package:fushi/src/pages/implementations/video_discovery_detail_page.dart';
import 'package:fushi/src/pages/implementations/video_discovery_page.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';

/// 下载中心的界面：「浏览」页、任务对话框、下载设置，以及发现条目上的下载动作
/// （`StoreRestrictedCapability.downloads` / `ModuleId.browse`）。
abstract interface class DownloadsUiFeature {
  /// 主导航的「浏览」页。
  Widget browsePage({
    required BrowseNavigationRequest? navigationRequest,
    required VideoDiscoveryController videoDiscoveryController,
    required VideoDiscoveryActions videoDiscoveryActions,
  });

  /// 手动添加下载任务。
  Future<void> showManualTaskDialog({
    required BuildContext context,
    required AppModel appModel,
    List<String> torrentPaths = const <String>[],
    DiscoveryMediaKind? initialDiscoveryKind,
    String? initialMagnet,
    String? initialTitle,
  });

  /// 番剧下载对话框。
  Widget animeDownloadDialog({
    String? initialSearchQuery,
    AniListMedia? initialMedia,
    int? initialEpisode,
  });

  /// 下载后端配置引导；返回用户是否真配完了。
  Future<bool> promptBackendSetup({
    required BuildContext context,
    required AppModel appModel,
  });

  /// 一条持久任务在任务清单里的样子（只读：不挂动作）。
  DownloadTaskEntry jobTaskEntry(
    VideoDownloadJobRow job, {
    required WidgetBuilder builder,
  });

  /// 下载一条种子类发现资源；契约同 `startDiscoveryItemDownload`。
  Future<DownloadStartResult> startTorrentItem({
    required BuildContext context,
    required AppModel appModel,
    required DiscoveryResourceItem item,
  });

  /// 视频发现条目上的下载动作。
  VideoDiscoveryDownloadFlows videoDiscoveryFlows(
    VideoDiscoveryDownloadPorts ports,
  );

  /// 「设置 › 下载」。
  SettingsDestination settingsDestination();

  /// 「在线服务 › Torznab 索引器」那一行的状态文字与页面正文。
  String indexersStatus(SettingsContext context);
  Widget indexersSettings(SettingsContext context);
}

/// 视频发现条目（卡片 / 详情页）上要用到下载中心的那几个动作。
abstract interface class VideoDiscoveryDownloadFlows {
  /// 搜资源并选一条下载。
  Future<void> searchResource(BuildContext context, VideoDiscoveryItem item);

  /// 订阅；已订阅则去管理。
  Future<void> subscribe(BuildContext context, VideoDiscoveryItem item);

  /// 搜字幕：装到已有视频旁，或挂到一条在飞的下载任务上。
  Future<void> searchSubtitle(BuildContext context, VideoDiscoveryItem item);

  /// 取消这些在飞的下载任务。
  Future<void> cancelDownloads(List<String> jobIds);

  /// 详情页「获取途径」里的 BT 搜索渠道。
  VideoAcquisitionChannelBackend torrentChannel(VideoDiscoveryItem item);
}

/// [VideoDiscoveryDownloadFlows] 要从首页拿的东西。
class VideoDiscoveryDownloadPorts {
  const VideoDiscoveryDownloadPorts({
    required this.appModel,
    required this.hostContext,
    required this.videoRepository,
    required this.promptBackendSetup,
    required this.managedSourcesOrPrompt,
    required this.resolveAliases,
    required this.openSubscriptions,
    required this.onVideoLibraryChanged,
    required this.showMessage,
  });

  final AppModel Function() appModel;

  /// 首页自己的 context；首页已经不在时为 null。
  final BuildContext? Function() hostContext;
  final VideoBookRepository Function() videoRepository;

  /// 后端没配好时的配置引导；返回用户是否真配完了。
  final Future<bool> Function(BuildContext context) promptBackendSetup;

  /// 受管视频来源；没有时引导补一个，仍没有回空表。
  final Future<List<MediaSourceRow>> Function(BuildContext context)
  managedSourcesOrPrompt;

  /// 搜资源前用作品详情补齐罗马字 / 英文别名；失败返回原条目。
  final Future<VideoDiscoveryItem> Function(VideoDiscoveryItem item)
  resolveAliases;

  /// 回到首页并打开下载页的订阅分区；去不了返回 false。
  final bool Function() openSubscriptions;
  final void Function() onVideoLibraryChanged;
  final void Function(BuildContext context, String message) showMessage;
}

/// 见 [DownloadsUiFeature]。
final RestrictedSlot<DownloadsUiFeature> downloadsUiFeature =
    RestrictedSlot<DownloadsUiFeature>('downloads ui');
