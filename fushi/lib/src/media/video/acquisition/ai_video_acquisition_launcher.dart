import 'dart:async';

import 'package:fushi/src/models/download_center_host.dart'
    show FullDownloadCenter;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/downloads/download_execution_target.dart';
import 'package:fushi/src/media/video/acquisition/app_video_acquisition_assembly.dart';
import 'package:fushi/src/media/video/acquisition/remote_video_acquisition_session.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/ai_settings_route.dart';
import 'package:fushi/src/pages/implementations/ai_video_acquisition_page.dart';
import 'package:fushi/src/pages/implementations/interconnect_network_check_page.dart';
import 'package:fushi/src/restricted/video_acquisition_ui_feature.dart';
import 'package:fushi/src/sync/interconnect_assistant_client.dart';
import 'package:fushi/src/sync/interconnect_download_client.dart';
import 'package:fushi/src/sync/interconnect_host_channel.dart';
import 'package:fushi/src/sync/interconnect_host_failure_text.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart' show MediaSourceRow;
import 'package:fushi_engine/ai/ai_video_acquisition_assistant.dart';
import 'package:fushi_engine/media/video/acquisition/video_acquisition_service.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi_engine/media/video/download/video_resource_registry.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:material_ui/material_ui.dart';

/// 首页「AI 下视频」入口的流程：解析执行设备 → 本机逐项引导配置 / 交给已配对的电脑 →
/// 推对话页。
class AiVideoAcquisitionLauncher {
  const AiVideoAcquisitionLauncher(this._launch);

  final AiVideoAcquisitionLaunch _launch;

  /// 打开「AI 下视频」对话页：组装全部端口后交给 [VideoAcquisitionService]。
  ///
  /// 前置按顺序逐个引导，配完即继续：AI 提供商未指派 → 推 AI 设置页；后端 runtime
  /// 没起 → 配置引导；没有受管视频来源 → 补来源引导。页面本身不挂 Riverpod，所有
  /// 能力按闭包注入，AI 提供商每次调用时现解析。
  Future<void> open(BuildContext context) async {
    final AppModel appModel = _launch.appModel;
    final String? initialQuery = _launch.initialQuery;
    // 「下载执行设备」指向已配对的电脑时，整场对话交给那台电脑：用它的 AI 指派、
    // 资源搜索与下载管线（手机这边既不需要 AI 提供商也不需要下载后端）。点名的设备
    // 连不上 / 不支持时如实报，不悄悄退回本机——与四个下载入口同一口径。
    final DownloadExecutionResolution execution =
        await resolveDownloadExecution(appModel);
    // 远端分支只用到 host 的地址（整场对话交给那台电脑），探测用的 client 立即释放。
    if (execution is DownloadExecutionRemote) execution.release();
    if (!context.mounted) return;
    switch (execution) {
      case final DownloadExecutionUnreachable unreachable:
        if (unreachable.failure == InterconnectHostFailure.unreachable) {
          showInterconnectUnreachableNotice(
            context,
            downloadExecutionUnreachableMessage(unreachable),
            services: _launch.networkCheckServices(),
            hostUrl: unreachable.url,
          );
          return;
        }
        _launch.showMessage(
          context,
          downloadExecutionUnreachableMessage(unreachable),
        );
        return;
      case DownloadExecutionRemote(:final HostDownloadTarget target):
        await _openRemoteAiVideoAcquisition(
          context,
          target.baseUrl,
          initialQuery,
        );
        return;
      case DownloadExecutionLocal():
        break;
    }
    if (!context.mounted) return;
    if (resolveVideoAcquireAiProvider(appModel.prefsRepo) == null) {
      _launch.showMessage(context, t.ai_assist_no_provider);
      await pushAiSettingsPage(context);
      if (!context.mounted ||
          resolveVideoAcquireAiProvider(appModel.prefsRepo) == null) {
        return;
      }
    }
    final VideoResourceRegistry? registry =
        appModel.downloadCenter.full.videoResourceRegistry;
    final VideoDownloadPipelineService? pipeline =
        appModel.downloadCenter.full.videoDownloadPipelineService;
    if (registry == null || pipeline == null) {
      unawaited(_launch.promptDownloadBackendSetup(context));
      return;
    }
    final List<MediaSourceRow> sources = await _launch.managedSourcesOrPrompt(
      context,
    );
    if (!context.mounted || sources.isEmpty) return;
    final VideoDiscoverySearch discovery = _launch.discovery();
    final VideoAcquisitionService service = createAppVideoAcquisitionService(
      host: appModel,
      searchWorks: discovery.load,
      discoveryService: discovery.service,
      registry: registry,
      pipeline: pipeline,
      sources: sources,
      locale: appModel.appLocale.toLanguageTag(),
    );
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => AiVideoAcquisitionPage(
            service: service,
            initialQuery: initialQuery,
            onConfigureBackend: _launch.promptDownloadBackendSetup,
          ),
        ),
      );
    } finally {
      service.dispose();
    }
  }

  /// 电脑代办：在「下载执行设备」那台 host 上开一场 AI 下视频会话，手机只渲染。
  /// host 开不了时按它给的短码说清楚缺什么（那台设备上没指派 AI / 下载没配好 /
  /// 版本太老），而不是笼统的「失败」。
  Future<void> _openRemoteAiVideoAcquisition(
    BuildContext context,
    String hostUrl,
    String? initialQuery,
  ) async {
    final InterconnectAssistantClient client = InterconnectAssistantClient(
      repo: SyncRepository(_launch.appModel.database),
    );
    final InterconnectCapabilityOutcome<HostAssistantTarget> outcome =
        await client.probeUrlOutcome(hostUrl);
    if (!context.mounted) {
      client.dispose();
      return;
    }
    // 每个 case 的后续工作都在 case 里做完，不把推迟赋值的 final 带出 switch：
    // Dart 3.14.0 对「switch 里赋值、之后被闭包捕获的推迟 final」AOT 编译崩溃
    // （dart-lang/sdk#64917，release 才暴露；修复 dart-lang/sdk@7848cfe821d）。
    // 升到含该修复的 Flutter 补丁版后可不再受此约束（守卫
    // test/build/aot_deferred_final_switch_capture_guard_test.dart 可删）。
    switch (outcome) {
      case InterconnectCapabilityAvailable<HostAssistantTarget>(
        :final HostAssistantTarget target,
      ):
        await _openRemoteAiVideoAcquisitionOn(
          context,
          client,
          target,
          initialQuery,
        );
      case InterconnectCapabilityUnavailable<HostAssistantTarget>(
        :final InterconnectHostFailure failure,
        :final String label,
        :final int? statusCode,
        :final InterconnectHostRef host,
      ):
        client.dispose();
        if (failure == InterconnectHostFailure.unreachable) {
          // 连不上：带「检测网络」直达检测页并定位到这台设备。
          if (context.mounted) {
            showInterconnectUnreachableNotice(
              context,
              t.download_execution_host_unreachable,
              services: _launch.networkCheckServices(),
              hostUrl: host.anchorUrl,
            );
          }
          return;
        }
        // 凭据 / 证书 / 配对 / 版本这类用户能动手解决的，说出具体原因。
        _launch.showMessage(
          context,
          interconnectHostFailureLine(
            failure,
            device: label,
            statusCode: statusCode,
          ),
        );
    }
  }

  /// host 探测可用后：确认它支持 AI 下视频、开会话、推页面。[client] 归本方法。
  Future<void> _openRemoteAiVideoAcquisitionOn(
    BuildContext context,
    InterconnectAssistantClient client,
    HostAssistantTarget target,
    String? initialQuery,
  ) async {
    if (!target.supports(kHostAssistantFeatureVideoAcquire)) {
      client.dispose();
      _showRemoteAiAcquisitionBlocked(
        context,
        target,
        target.reason ?? kHostAssistantReasonUnsupported,
      );
      return;
    }
    final RemoteVideoAcquisitionSession session;
    try {
      session = await RemoteVideoAcquisitionSession.open(
        client: client,
        target: target,
        locale: _launch.appModel.appLocale.toLanguageTag(),
      );
    } on HostAssistantException catch (error) {
      // 会话没开成：client 仍归这里。
      client.dispose();
      if (!context.mounted) return;
      if (error.code == 'http_409') {
        _showRemoteAiAcquisitionBlocked(
          context,
          target,
          error.detail ?? kHostAssistantReasonNotReady,
        );
      } else {
        _launch.showMessage(context, t.download_execution_host_unreachable);
      }
      return;
    } on Exception {
      client.dispose();
      if (context.mounted) {
        _launch.showMessage(context, t.download_execution_host_unreachable);
      }
      return;
    }
    if (!context.mounted) {
      session.dispose();
      return;
    }
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => AiVideoAcquisitionPage(
            service: session,
            initialQuery: initialQuery,
            executorLabel: target.label,
          ),
        ),
      );
    } finally {
      session.dispose();
    }
  }

  /// host 开不了会话：按短码说清楚缺什么。
  void _showRemoteAiAcquisitionBlocked(
    BuildContext context,
    HostAssistantTarget target,
    String reason,
  ) {
    _launch.showMessage(context, switch (reason) {
      kHostAssistantReasonNoProvider => t.ai_video_acquire_remote_no_provider(
        device: target.label,
      ),
      kHostAssistantReasonNotReady => t.ai_video_acquire_remote_not_ready(
        device: target.label,
      ),
      _ => t.ai_video_acquire_remote_unsupported(device: target.label),
    });
  }
}
