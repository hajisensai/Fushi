/// AI 指派的只读来源：提供商清单、「哪个功能用哪家」、联网资料站。
///
/// AI 调用层（`ai_video_*_assistant.dart`）只认这个接口，不认宿主的偏好实现：app
/// 由 `PreferencesRepository` 实现（设备本地偏好，设置页即时生效），无头服务端由
/// 配置文件的 `ai:` 段实现。调用层**每次被问时现取**，所以宿主改了配置立即生效。
library;

import 'package:fushi_engine/ai/ai_feature.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/ai/web_knowledge.dart';
import 'package:fushi_engine/ai/web_search.dart';

abstract interface class AiSettingsSource {
  /// 用户配置的提供商（含未启用 / 没配全的；可用性由 [AiFeatureAssignments.resolve] 判）。
  List<AiProviderConfig> get aiProviders;

  /// 功能 → 提供商的指派。
  AiFeatureAssignments get aiFeatureAssignments;

  /// 实际要查的联网资料站；空 = 不联网查资料。
  List<WebKnowledgeSite> get aiWebKnowledgeSites;

  /// 通用联网搜索后端；null 或 `!isUsable` = 不联网搜索。
  WebSearchConfig? get aiWebSearch;
}

/// 「某个功能该问哪家 AI」的唯一解析口：调用层与宿主都从这里取，不自己拿指派表去解
/// （`fushi/test/ops/ai_route_guard_test.dart`）。
extension AiFeatureProviderResolution on AiSettingsSource {
  /// 这次调用里 [feature] 该问谁（外部 AI 自己做时是占位提供商）；null = 没指派可用的。
  AiProviderConfig? resolveAiFeatureProvider(AiFeature feature) =>
      aiFeatureAssignments.resolve(feature, aiProviders);

  /// [feature] 配的是哪家，不看这次调用由谁做：给人看的名字、配置有没有换过。
  AiProviderConfig? configuredAiFeatureProvider(AiFeature feature) =>
      aiFeatureAssignments.configured(feature, aiProviders);
}
