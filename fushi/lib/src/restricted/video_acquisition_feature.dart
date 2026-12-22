import 'dart:ui' show Locale;

import 'package:fushi/src/models/download_center_host.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';

/// 「AI 下视频」组合根从宿主读的东西（AppModel 实现）：本机偏好与库、模块开关、下载中心、
/// 界面语言。窄接口让组合根不经 import 链连到 AppModel（互联 host 装配体也只依赖它）。
abstract interface class VideoAcquisitionHostContext {
  /// 当前这一代的偏好仓库。
  PreferencesRepository get prefsRepo;

  /// 当前这一代的连接。
  FushiDatabase get database;

  /// 模块开关（浏览模块 / AI 模块门）。
  ModuleVisibility get moduleVisibility;

  /// 下载中心（资源 registry、下载管线、受管来源、订阅检查）。
  DownloadCenterHost get downloadCenter;

  /// 本机界面语言（对端没给 locale 时 AI 解析提示词按它写）。
  Locale get appLocale;
}

/// 「AI 下视频」的互联 host 会话面（搜资源 + 下载：`externalDiscovery` 与 `downloads`）。
/// 本机对话页在 `video_acquisition_ui_feature.dart`。
typedef VideoAcquisitionAssistantFactory =
    HostAssistantProvider Function(VideoAcquisitionHostContext host);

final RestrictedSlot<VideoAcquisitionAssistantFactory>
videoAcquisitionAssistant = RestrictedSlot<VideoAcquisitionAssistantFactory>(
  'video acquisition assistant',
);

/// 本机「AI 下视频」会话的 provider；本构建没有它时回「已关闭」，与合规门关着同一短码。
HostAssistantProvider videoAcquisitionAssistantHostFor(
  VideoAcquisitionHostContext host,
) =>
    videoAcquisitionAssistant.orNull?.call(host) ??
    const UnavailableHostAssistantProvider(kHostAssistantReasonDisabled);
