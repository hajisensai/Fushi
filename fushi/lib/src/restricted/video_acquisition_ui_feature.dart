import 'package:flutter/widgets.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/sync/interconnect_network_check.dart';
import 'package:fushi_core/fushi_core.dart' show MediaSourceRow;
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_service.dart';

/// 搜作品的入口与它背后的发现服务。
typedef VideoDiscoverySearch = ({
  Future<ProviderBatchResult<VideoDiscoveryPage>> Function(
    VideoDiscoveryRequest request,
  )
  load,
  VideoDiscoveryService? service,
});

/// 打开「AI 下视频」对话页要从首页拿的东西。
class AiVideoAcquisitionLaunch {
  const AiVideoAcquisitionLaunch({
    required this.appModel,
    required this.initialQuery,
    required this.networkCheckServices,
    required this.discovery,
    required this.promptDownloadBackendSetup,
    required this.managedSourcesOrPrompt,
    required this.showMessage,
  });

  final AppModel appModel;
  final String? initialQuery;
  final InterconnectNetworkCheckServices Function() networkCheckServices;

  /// 首页的发现服务与它的搜索入口：调用那一刻按当前配置取（配置引导可能刚改过它）。
  final VideoDiscoverySearch Function() discovery;
  final Future<bool> Function(BuildContext context) promptDownloadBackendSetup;

  /// 受管视频来源；没有时引导补一个，仍没有回空表。
  final Future<List<MediaSourceRow>> Function(BuildContext context)
  managedSourcesOrPrompt;
  final void Function(BuildContext context, String message) showMessage;
}

/// 「AI 下视频」的本机界面：对话页（本机执行，或交给「下载执行设备」指向的电脑）与设置段。
abstract interface class VideoAcquisitionUiFeature {
  Future<void> open(BuildContext context, AiVideoAcquisitionLaunch launch);

  SettingsSection settingsSection();
}

final RestrictedSlot<VideoAcquisitionUiFeature> videoAcquisitionUi =
    RestrictedSlot<VideoAcquisitionUiFeature>('video acquisition ui');
