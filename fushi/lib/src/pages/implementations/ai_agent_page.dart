/// 「AI 助手」对话界面（spec `docs/specs/2026-10-26-ai-operations-agent-design.md`
/// §5、§6.2、§6.4）：整页、手机半屏浮层、桌面靠边侧栏三种外壳共用
/// [AiAgentConversation]，渲染同一个 [AiAgentController] 的会话——从浮层展开成
/// 整页不丢对话。
///
/// 条目按 [AgentEntry] 渲染：写操作带「改前 → 改后」与「撤销」；不可逆 / 装扩展
/// 的确认卡片只能在这里点（模型代答不了）；候选卡片交给用户点选。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
import 'package:fushi/src/models/app_model.dart'
    show interconnectNetworkCheckServicesProvider;
import 'package:fushi_engine/ai/agent/agent_session.dart';
import 'package:fushi_engine/ai/agent/agent_tool.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/ai/web_search.dart' show WebSearchConfig;
import 'package:intl/intl.dart' show Intl, NumberFormat;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

import 'package:fushi/src/ai/agent/ai_agent_controller.dart';
import 'package:fushi/src/ai/agent/ai_agent_conversation_controller.dart';
import 'package:fushi/src/ai/agent/remote_ai_agent_session.dart';
import 'package:fushi/src/sync/interconnect_assistant_client.dart';
import 'package:fushi/src/sync/interconnect_host_channel.dart';
import 'package:fushi/src/sync/interconnect_host_failure_text.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/assistant/host_assistant.dart';
import 'package:fushi/src/ai/agent/ai_agent_in_process_ops.dart';
import 'package:fushi/src/ai/ai_agent_web_search_policy.dart';
import 'package:fushi/src/models/preferences_repository.dart'
    show kAiAgentExecutorLocal, kAiAgentExecutorRemote;
import 'package:fushi/src/ocr/screen_ocr_language.dart';
import 'package:fushi/src/ocr/screen_text_capture.dart'
    show screenTextCaptureSupported;
import 'package:fushi/src/ops/app_op_context.dart';
import 'package:fushi/src/pages/implementations/ai_provider_settings_section.dart'
    show aiFailureText;
import 'package:fushi/src/pages/implementations/ai_agent_screen_text.dart';
import 'package:fushi/src/pages/implementations/ai_agent_sessions.dart';
import 'package:fushi/src/pages/implementations/ai_settings_route.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_markdown_body.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show fushiFloatingPillDecoration;
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/apple/apple_radii.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/pages/implementations/interconnect_network_check_page.dart'
    show showInterconnectUnreachableNotice;
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi/src/utils/components/fushi_latest_list.dart';

/// 侧栏 / 浮层判宽阈值：宽于它的窗口用靠边侧栏，窄的用底部半屏面板。
const double kAiAgentSidePanelBreakpoint = 840;

/// 靠边侧栏的宽度（窗口放不下时收到窗口宽减去两侧外边距）。
const double kAiAgentSidePanelWidth = 440;

/// 靠边侧栏与窗口边缘的外边距。
const double kAiAgentSidePanelMargin = 12;

/// 底部半屏面板占窗口高度的比例。
const double kAiAgentBottomSheetHeightFactor = 0.55;

/// [AiAgentSidePanelFrame] 里定尺寸那一层的 key，测试按它量尺寸。
const ValueKey<String> kAiAgentSidePanelKey = ValueKey<String>(
  'ai-agent-side-panel',
);

/// 浮层摆成靠边侧栏（true）还是底部半屏面板（false）。
///
/// 宽窗口（≥ [kAiAgentSidePanelBreakpoint]）与**横屏窗口**都用侧栏：底部面板只拿
/// 窗口高度的 [kAiAgentBottomSheetHeightFactor]，横屏手机（如播视频时的 792×360dp）
/// 只剩 ~198dp，一打开就低于 [kAiAgentTightHeight]，被压成标题 + 输入框、对话几乎
/// 看不见；横屏的富余在宽度上，侧栏吃满窗口高度，视频仍露在另一侧（反馈
/// cP3rFztWT2）。竖屏窄窗口照旧弹底部半屏面板。
bool aiAgentUsesSidePanel(Size window) =>
    window.width >= kAiAgentSidePanelBreakpoint || window.width > window.height;

/// 侧栏宽度：[kAiAgentSidePanelWidth]；窄横屏窗口里不超过窗口宽减两侧外边距。
double aiAgentSidePanelWidth(Size window) {
  final double available = window.width - kAiAgentSidePanelMargin * 2;
  if (available <= 0) return 0;
  return available < kAiAgentSidePanelWidth
      ? available
      : kAiAgentSidePanelWidth;
}

/// 浮层 / 侧栏里对话区可用高度低于它（横屏手机弹出软键盘时只剩 130~175dp）就进
/// 「紧凑」排版：藏掉标题栏和上下文 chip，只留对话列表 + 输入栏。否则标题栏 + chip
/// 把高度吃光，输入框被裁掉，用户既输入不了也滚不动。
const double kAiAgentTightHeight = 200;

/// 紧凑排版里上下文 / 屏幕附件 chip 收进输入行左侧，最多占输入行宽度的这个比例，
/// 剩下的留给输入框。
const double kAiAgentTightAttachmentWidthFactor = 0.4;

/// 装扩展类操作（D9）：确认卡片换成「要安装这个扩展吗？」的标题。
final RegExp _kExtensionInstallOp = RegExp(
  r'^online\.(extension\.(install|update)\w*|repo\.add)$',
);

/// 联网搜索确认卡里写的后端名：本机配的那个后端；没配（远端执行等）写泛称。
String _agentWebSearchBackendName() {
  final WebSearchConfig? config =
      appOpContext?.appModel.prefsRepo.aiWebSearchConfig;
  return config == null
      ? t.ai_web_search_backend
      : webSearchBackendLabel(config);
}

/// 打开 AI 助手（悬浮球「AI」、首页卡片、快捷键共用这一个入口）。
///
/// 没指派提供商时不开会话、不发请求：提示并引导去「设置 › 模型 › LLM」
/// （BUG-2694 的约定）。竖屏窄窗口弹底部半屏面板，宽屏 / 横屏从右侧滑出侧栏
/// （[aiAgentUsesSidePanel]）。
///
/// [initialPrompt]（首页 AI 块里直接输入的那句）：浮层里的对话就绪后当作用户的第一
/// 句话直接发出，与在浮层输入框里回车同一条路径（带同样的页面上下文）。只发一次：
/// 浮层里切换「本地 / 远端 AI」重建对话区时不重发。没指派提供商时浮层根本不开，
/// 这句话也就不会发出去（只引导去设置）。
///
/// 返回浮层是否真的开过（关掉后才完成）：false = 没开（没指派提供商只引导去设置 /
/// 宿主已卸载），调用方据此把没发出去的 [initialPrompt] 还给用户，不让它丢掉。
Future<bool> openAiAgent(
  BuildContext context, {
  AgentUiContext? uiContext,
  String? initialPrompt,
}) async {
  final _AiAgentResolution? resolution = await _resolveAiAgentConversation(
    context,
  );
  if (resolution == null || !context.mounted) return false;
  final AiAgentInitialPrompt? prompt = AiAgentInitialPrompt.of(initialPrompt);
  if (aiAgentUsesSidePanel(MediaQuery.sizeOf(context))) {
    await _showSidePanel(context, resolution, uiContext, prompt);
    return true;
  }
  await adaptiveModalSheet<void>(
    context: context,
    expandable: true,
    builder: (BuildContext sheetContext) => SizedBox(
      height:
          MediaQuery.sizeOf(sheetContext).height *
          kAiAgentBottomSheetHeightFactor,
      child: _AiAgentExecutorSwitcher(
        initial: resolution,
        builder:
            (
              BuildContext _,
              AiAgentConversationController controller,
              _AiAgentExecutorToggle? toggle,
            ) => AiAgentConversation(
              controller: controller,
              uiContext: uiContext,
              initialPrompt: prompt,
              compact: true,
              onSwitchExecutor: toggle?.onSwitch,
              switchExecutorTooltip: toggle?.tooltip,
              onExpand: () {
                Navigator.of(sheetContext).pop();
                unawaited(pushAiAgentPage(context, uiContext: uiContext));
              },
            ),
      ),
    ),
  );
  return true;
}

/// 浮层打开时随带的第一句话（[openAiAgent] 的 `initialPrompt`）：一次性的，
/// [take] 只在第一次返回文本，之后恒为 null——浮层里切换执行端会以新的控制器
/// 重建对话区，重建出来的那一份拿不到它，不会把同一句话再发一遍。
class AiAgentInitialPrompt {
  AiAgentInitialPrompt._(this._text);

  /// [text] 去掉首尾空白后为空（或 null）时返回 null：没有要发的话。
  static AiAgentInitialPrompt? of(String? text) {
    final String trimmed = text?.trim() ?? '';
    return trimmed.isEmpty ? null : AiAgentInitialPrompt._(trimmed);
  }

  String? _text;

  /// 取走这句话（只有第一次非 null）。
  String? take() {
    final String? text = _text;
    _text = null;
    return text;
  }
}

/// 把交出去却没发成的一句话还给输入框（对话输入栏与首页 AI 块共用，两套设计
/// 系统同一份）。输入框这期间可能已有用户新打的字：**两边都留**——还回来的在前、
/// 新打的在后，中间换行隔开，光标落在末尾；不覆盖，也不因为有新字就丢掉旧的。
void returnAiAgentDraft(TextEditingController input, String text) {
  final String current = input.text;
  final String merged = current.trim().isEmpty ? text : '$text\n$current';
  input.value = TextEditingValue(
    text: merged,
    selection: TextSelection.collapsed(offset: merged.length),
  );
}

/// 整页（浮层右上角「展开成整页」也走这里）。
Future<void> pushAiAgentPage(
  BuildContext context, {
  AgentUiContext? uiContext,
}) async {
  final _AiAgentResolution? resolution = await _resolveAiAgentConversation(
    context,
  );
  if (resolution == null || !context.mounted) return;
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (BuildContext _) => _AiAgentExecutorSwitcher(
        initial: resolution,
        builder:
            (
              BuildContext _,
              AiAgentConversationController controller,
              _AiAgentExecutorToggle? toggle,
            ) => AiAgentPage(
              controller: controller,
              uiContext: uiContext,
              onSwitchExecutor: toggle?.onSwitch,
              switchExecutorTooltip: toggle?.tooltip,
            ),
      ),
    ),
  );
}

/// 一次解析的结果：用哪个控制器；本机配了 AI、又有已配对的「下载执行设备」时界面上
/// 出「本地 AI / 远端 AI」切换（[canSwitch]，BUG-4067）。
class _AiAgentResolution {
  const _AiAgentResolution(
    this.controller, {
    required this.canSwitch,
    this.remoteLabel,
  });

  final AiAgentConversationController controller;
  final bool canSwitch;

  /// 执行设备的名字（切换按钮的提示文字用）。
  final String? remoteLabel;
}

/// 本机还是远端（spec §6.5）——**只在这里决定**，[openAiAgent] / [pushAiAgentPage] /
/// 界面上的「本地 AI / 远端 AI」切换共用：
///
/// - 用户在界面上选过（偏好 `ai_agent_executor`）就按选的来；[executor] 非空 = 此刻
///   切换要的那一边（切换失败时返回 null，调用方保持现状）；
/// - 没选过：本机给「AI 助手」指派了提供商 → 本机会话；否则「下载执行设备」（与 AI
///   下视频远端同一个设置）指向一台已配对设备、且它宣告了 `agent` → 整场会话交给它
///   跑（复用正在用的那场，浮层 / 整页不丢对话）；
/// - 远端连不上 / 开不了 → 如实报原因。本机没配 AI 时**不**退回本机；本机配了 AI、
///   只是上次选了远端时开本机那场（切换按钮还在，用户能再切）；
/// - 都没有 → 保持现状：引导去「设置 › 模型 › LLM」，不发任何请求。
Future<_AiAgentResolution?> _resolveAiAgentConversation(
  BuildContext context, {
  String? executor,
}) async {
  final AiAgentController? local = AiAgentController.instanceOrNull;
  if (local == null) return null;
  final opContext = appOpContext;
  final String url =
      opContext?.appModel.prefsRepo.downloadExecutionHostUrl ?? '';
  SyncRepository? repo;
  FushiClientUrl? paired;
  if (opContext != null && url.isNotEmpty) {
    repo = SyncRepository(opContext.appModel.database);
    // 解绑 / 停用了那台设备：偏好停在死地址上，按「没设执行设备」处理（与下载
    // 入口 resolveDownloadExecution 同一判据）。
    paired = interconnectPeerRepresentativeOf(
      await repo.getHostIdentityBook(),
      url,
    );
  }
  if (!context.mounted) return null;
  final bool localReady = local.hasProvider;
  final String? remoteLabel = paired == null ? null : paired.deviceName ?? url;
  final bool canSwitch = localReady && paired != null;
  final String wanted =
      executor ?? opContext?.appModel.prefsRepo.aiAgentExecutor ?? '';

  Future<_AiAgentResolution?> openLocal() async {
    if (!localReady) {
      await _guideToProviderSettings(context);
      return null;
    }
    await local.syncWithActiveProfile();
    return _AiAgentResolution(
      local,
      canSwitch: canSwitch,
      remoteLabel: remoteLabel,
    );
  }

  final bool useRemote =
      paired != null &&
      wanted != kAiAgentExecutorLocal &&
      (wanted == kAiAgentExecutorRemote || !localReady);
  if (!useRemote) {
    if (executor == kAiAgentExecutorRemote) {
      // 要切到远端，可执行设备已经解绑了。
      _showAiAgentMessage(
        context,
        t.ai_agent_remote_unreachable(device: remoteLabel ?? url),
      );
      return null;
    }
    return openLocal();
  }
  final RemoteAiAgentSession? remote = await _openRemoteAiAgent(
    context,
    local: local,
    repo: repo!,
    url: url,
    deviceLabel: remoteLabel!,
    locale: opContext!.appModel.appLocale.toLanguageTag(),
  );
  if (!context.mounted) return null;
  if (remote != null) {
    return _AiAgentResolution(
      remote,
      canSwitch: canSwitch,
      remoteLabel: remoteLabel,
    );
  }
  // 原因已经报过了。界面上要切过去的：保持现状；入口打开的：本机能用就开本机。
  if (executor != null || !localReady) return null;
  return openLocal();
}

/// 在「下载执行设备」上开（或复用）一场远端会话；开不了时提示原因、返回 null。
///
/// 手上那场不能再用（会话没了 / 换了执行设备）就关掉换新的。它那里没送到、还没
/// 人取的话（发送回执）交给接手的控制器：新开的那场；开不了就交给本机控制器
/// [local]——不随被关掉的会话对象丢弃。
Future<RemoteAiAgentSession?> _openRemoteAiAgent(
  BuildContext context, {
  required AiAgentController local,
  required SyncRepository repo,
  required String url,
  required String deviceLabel,
  required String locale,
}) async {
  final RemoteAiAgentSession? existing = RemoteAiAgentSession.active;
  // 认的是「那台 host」：偏好存的那条地址与会话当初经的地址可以不同。
  if (existing != null &&
      existing.isUsable &&
      existing.target.hostRef ==
          interconnectHostRefForUrl(await repo.getHostIdentityBook(), url)) {
    return existing;
  }
  existing?.dispose();
  if (!context.mounted) {
    existing?.bequeathSendReports(local);
    return null;
  }
  final RemoteAiAgentSession? opened = await _openFreshRemoteAiAgent(
    context,
    repo: repo,
    url: url,
    deviceLabel: deviceLabel,
    locale: locale,
  );
  existing?.bequeathSendReports(opened ?? local);
  return opened;
}

/// 探测执行设备并在上面新开一场远端会话；开不了时提示原因、返回 null。
Future<RemoteAiAgentSession?> _openFreshRemoteAiAgent(
  BuildContext context, {
  required SyncRepository repo,
  required String url,
  required String deviceLabel,
  required String locale,
}) async {
  final InterconnectAssistantClient client = InterconnectAssistantClient(
    repo: repo,
  );
  final InterconnectCapabilityOutcome<HostAssistantTarget> outcome =
      await client.probeUrlOutcome(url);
  if (!context.mounted) {
    client.dispose();
    return null;
  }
  // 不把推迟赋值的 final 带出 switch：Dart 3.14.0 对「switch 里赋值、之后被闭包
  // 捕获的推迟 final」AOT 编译崩溃（dart-lang/sdk#64917，只在 release 暴露；修复
  // dart-lang/sdk@7848cfe821d）。这里眼下没有闭包捕获，但一起改成不推迟赋值的
  // 形状，免得以后加闭包时复发。升到含该修复的 Flutter 补丁版后可不再受此约束。
  switch (outcome) {
    case InterconnectCapabilityAvailable<HostAssistantTarget>(
      :final HostAssistantTarget target,
    ):
      return _openRemoteAiAgentOn(
        context,
        client: client,
        target: target,
        locale: locale,
      );
    case InterconnectCapabilityUnavailable<HostAssistantTarget>(
      :final InterconnectHostFailure failure,
      :final int? statusCode,
      :final InterconnectHostRef host,
    ):
      client.dispose();
      if (failure == InterconnectHostFailure.unreachable) {
        // 连不上：带「检测网络」直达检测页并定位到这台设备（手输地址失效时顺带
        // 提示换成局域网里找到的新地址）。
        showInterconnectUnreachableNotice(
          context,
          t.ai_agent_remote_unreachable(device: deviceLabel),
          services: ProviderScope.containerOf(
            context,
            listen: false,
          ).read(interconnectNetworkCheckServicesProvider),
          hostUrl: host.anchorUrl,
        );
        return null;
      }
      _showAiAgentMessage(
        context,
        interconnectHostFailureLine(
          failure,
          device: deviceLabel,
          statusCode: statusCode,
        ),
      );
      return null;
  }
}

/// host 探测可用后：确认它支持 agent、开会话。[client] 归本函数。
Future<RemoteAiAgentSession?> _openRemoteAiAgentOn(
  BuildContext context, {
  required InterconnectAssistantClient client,
  required HostAssistantTarget target,
  required String locale,
}) async {
  if (!target.supports(kHostAssistantFeatureAgent)) {
    client.dispose();
    _showAiAgentMessage(
      context,
      _remoteBlockedText(
        target.label,
        target.reasonFor(kHostAssistantFeatureAgent),
      ),
    );
    return null;
  }
  try {
    final RemoteAiAgentSession session = await RemoteAiAgentSession.open(
      client: client,
      target: target,
      locale: locale,
    );
    if (!context.mounted) {
      session.dispose();
      return null;
    }
    RemoteAiAgentSession.active = session;
    return session;
  } on HostAssistantException catch (error) {
    // 会话没开成：client 仍归这里。
    client.dispose();
    if (context.mounted) {
      _showAiAgentMessage(
        context,
        error.code == 'http_409'
            ? _remoteBlockedText(
                target.label,
                error.detail ?? kHostAssistantReasonNotReady,
              )
            : t.ai_agent_remote_unreachable(device: target.label),
      );
    }
    return null;
  } on Object {
    client.dispose();
    if (context.mounted) {
      _showAiAgentMessage(
        context,
        t.ai_agent_remote_unreachable(device: target.label),
      );
    }
    return null;
  }
}

/// 「本地 AI / 远端 AI」切换按钮要的东西。
class _AiAgentExecutorToggle {
  const _AiAgentExecutorToggle({required this.onSwitch, required this.tooltip});

  /// null = 正在切换（按钮暂时不可点）。
  final VoidCallback? onSwitch;
  final String tooltip;
}

/// 「本地 AI」「远端 AI」切换的外壳（BUG-4067）：持有当前控制器，切换时重新解析
/// 另一边、记住用户的选择（偏好 `ai_agent_executor`），对话区淡入淡出换成另一边的
/// 那场。切走的那一边不关：本机会话是单例，远端会话留在 [RemoteAiAgentSession.active]，
/// 切回来接着说。切换失败（远端连不上）原因已提示，保持现状。
class _AiAgentExecutorSwitcher extends StatefulWidget {
  const _AiAgentExecutorSwitcher({
    required this.initial,
    required this.builder,
  });

  final _AiAgentResolution initial;
  final Widget Function(
    BuildContext context,
    AiAgentConversationController controller,
    _AiAgentExecutorToggle? toggle,
  )
  builder;

  @override
  State<_AiAgentExecutorSwitcher> createState() =>
      _AiAgentExecutorSwitcherState();
}

class _AiAgentExecutorSwitcherState extends State<_AiAgentExecutorSwitcher> {
  late AiAgentConversationController _controller = widget.initial.controller;
  bool _switching = false;

  bool get _remote => _controller.executorLabel != null;

  Future<void> _switch() async {
    if (_switching) return;
    setState(() => _switching = true);
    final String target = _remote
        ? kAiAgentExecutorLocal
        : kAiAgentExecutorRemote;
    final _AiAgentResolution? next = await _resolveAiAgentConversation(
      context,
      executor: target,
    );
    if (next != null) {
      await appOpContext?.appModel.prefsRepo.setAiAgentExecutor(target);
    }
    if (!mounted) return;
    setState(() {
      _switching = false;
      if (next != null) _controller = next.controller;
    });
  }

  @override
  Widget build(BuildContext context) {
    final _AiAgentExecutorToggle? toggle = widget.initial.canSwitch
        ? _AiAgentExecutorToggle(
            onSwitch: _switching ? null : () => unawaited(_switch()),
            tooltip: _remote
                ? t.ai_agent_executor_use_local
                : t.ai_agent_executor_use_remote(
                    device: widget.initial.remoteLabel ?? '',
                  ),
          )
        : null;
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      child: KeyedSubtree(
        key: ObjectKey(_controller),
        child: widget.builder(context, _controller, toggle),
      ),
    );
  }
}

String _remoteBlockedText(String device, String reason) => switch (reason) {
  kHostAssistantReasonNoProvider => t.ai_agent_remote_no_provider(
    device: device,
  ),
  kHostAssistantReasonNotReady => t.ai_agent_remote_not_ready(device: device),
  kHostAssistantReasonDisabled => t.ai_agent_remote_disabled(device: device),
  _ => t.ai_agent_remote_unsupported(device: device),
};

void _showAiAgentMessage(BuildContext context, String message) {
  final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) {
    FushiToast.show(msg: message);
    return;
  }
  messenger.showSnackBar(
    FushiSnackBar(content: Text(message), duration: const Duration(seconds: 6)),
  );
}

Future<void> _guideToProviderSettings(BuildContext context) async {
  final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) {
    FushiToast.show(msg: t.ai_agent_no_provider);
    return;
  }
  messenger.showSnackBar(
    FushiSnackBar(
      content: Text(t.ai_agent_no_provider),
      duration: const Duration(seconds: 8),
      action: SnackBarAction(
        label: t.ai_agent_open_settings,
        onPressed: () {
          final opContext = appOpContext;
          if (opContext != null) {
            unawaited(
              openAiAgentSettingsRow(opContext, kAiAgentProviderSettingsItem),
            );
          } else {
            unawaited(pushAiSettingsPage(context));
          }
        },
      ),
    ),
  );
}

Future<void> _showSidePanel(
  BuildContext context,
  _AiAgentResolution resolution,
  AgentUiContext? uiContext,
  AiAgentInitialPrompt? initialPrompt,
) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black.withValues(alpha: 0.12),
    transitionDuration: fushiMotionDuration(context, FushiMotion.medium),
    pageBuilder:
        (
          BuildContext dialogContext,
          Animation<double> animation,
          Animation<double> secondaryAnimation,
        ) {
          return AiAgentSidePanelFrame(
            child: _AiAgentExecutorSwitcher(
              initial: resolution,
              builder:
                  (
                    BuildContext _,
                    AiAgentConversationController controller,
                    _AiAgentExecutorToggle? toggle,
                  ) => AiAgentConversation(
                    controller: controller,
                    uiContext: uiContext,
                    initialPrompt: initialPrompt,
                    compact: true,
                    onSwitchExecutor: toggle?.onSwitch,
                    switchExecutorTooltip: toggle?.tooltip,
                    onExpand: () {
                      Navigator.of(dialogContext).pop();
                      unawaited(pushAiAgentPage(context, uiContext: uiContext));
                    },
                  ),
            ),
          );
        },
    transitionBuilder:
        (
          BuildContext context,
          Animation<double> animation,
          Animation<double> secondaryAnimation,
          Widget child,
        ) {
          final Animation<double> curved = CurvedAnimation(
            parent: animation,
            curve: FushiMotion.enter,
            reverseCurve: FushiMotion.exit,
          );
          final bool rtl = Directionality.of(context) == TextDirection.rtl;
          return FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: Offset(rtl ? -0.12 : 0.12, 0),
                end: Offset.zero,
              ).animate(curved),
              child: child,
            ),
          );
        },
  );
}

/// 靠边侧栏的外框：贴窗口尾侧、吃满窗口高度（减外边距），软键盘弹起时整块抬到
/// 键盘上方（对话框路由不会自己让位）；宽度按 [aiAgentSidePanelWidth]。表面 MD3 用
/// surfaceContainerLow 面板，Apple 用 [FushiAppleDialogPanel]。
class AiAgentSidePanelFrame extends StatelessWidget {
  const AiAgentSidePanelFrame({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final double keyboard = MediaQuery.viewInsetsOf(context).bottom;
    // 对话框路由不套 SafeArea：横屏手机 / iPhone 的刘海、挖孔与 Home 指示条落在
    // 侧栏所在的尾侧与底边，外边距要叠上系统安全区，否则输入栏被遮。软键盘弹起时
    // paddingOf 的底边已归零，与 viewInsets 不重复。
    final EdgeInsets safe = MediaQuery.paddingOf(context);
    final Size window = MediaQuery.sizeOf(context);
    final Widget sized = SizedBox(
      key: kAiAgentSidePanelKey,
      width: aiAgentSidePanelWidth(
        Size(window.width - safe.horizontal, window.height),
      ),
      height: double.infinity,
      child: child,
    );
    final Widget surface = FushiSkinSwitch(
      apple: (_) => FushiAppleDialogPanel(radius: 24, child: sized),
      material: (BuildContext context) => Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        elevation: 6,
        borderRadius: FushiBorderRadius.dialog,
        clipBehavior: Clip.antiAlias,
        child: sized,
      ),
    );
    return Align(
      alignment: AlignmentDirectional.centerEnd,
      child: AnimatedPadding(
        duration: fushiMotionDuration(context, FushiMotion.short),
        curve: FushiMotion.standard,
        padding:
            const EdgeInsets.all(kAiAgentSidePanelMargin) +
            safe +
            EdgeInsets.only(bottom: keyboard),
        child: surface,
      ),
    );
  }
}

/// 会话列表常驻在整页左侧的宽度（窗口宽于 [kAiAgentSidePanelBreakpoint] 时）。
const double kAiAgentSessionsColumnWidth = 300;

/// 「会话」按钮（弹出会话列表）。
const ValueKey<String> kAiAgentSessionsButtonKey = ValueKey<String>(
  'ai-agent-sessions',
);

/// 「本地 AI / 远端 AI」切换按钮（BUG-4067）。
const ValueKey<String> kAiAgentExecutorSwitchKey = ValueKey<String>(
  'ai-agent-executor-switch',
);

/// 整页外壳。宽屏把会话列表常驻在对话左侧；窄屏在页头放「会话」按钮弹出列表。
/// 执行设备是老版本、没有会话历史时（[AiAgentConversationController.sessionLibrary]
/// 为 null）两者都不出现。
class AiAgentPage extends StatelessWidget {
  const AiAgentPage({
    required this.controller,
    this.uiContext,
    this.onSwitchExecutor,
    this.switchExecutorTooltip,
    super.key,
  });

  final AiAgentConversationController controller;
  final AgentUiContext? uiContext;

  /// 「本地 AI / 远端 AI」切换；null（[switchExecutorTooltip] 也为 null）= 不出按钮，
  /// 只有 [switchExecutorTooltip] = 正在切换。
  final VoidCallback? onSwitchExecutor;
  final String? switchExecutorTooltip;

  @override
  Widget build(BuildContext context) {
    final AiAgentSessionLibrary? library = controller.sessionLibrary;
    final bool sideList =
        library != null &&
        MediaQuery.sizeOf(context).width >= kAiAgentSidePanelBreakpoint;
    return FushiPageScaffold(
      masthead: true,
      title: t.ai_agent_title,
      actions: <Widget>[
        if (switchExecutorTooltip != null)
          ListenableBuilder(
            listenable: controller,
            builder: (BuildContext _, Widget? _) => FushiIconButtonControl(
              key: kAiAgentExecutorSwitchKey,
              tooltip: switchExecutorTooltip,
              // 忙着时不切（与「新对话」、输入栏同一判据）。
              onPressed: controller.busy ? null : onSwitchExecutor,
              icon: const FushiIcon(FushiIcons.devices),
            ),
          ),
        if (library != null && !sideList)
          FushiIconButton(
            key: kAiAgentSessionsButtonKey,
            tooltip: t.ai_agent_sessions_title,
            onTap: () => unawaited(showAiAgentSessionsSheet(context, library)),
            icon: FushiIcons.history,
          ),
      ],
      body: SafeArea(
        top: false,
        bottom: false,
        child: Builder(
          builder: (BuildContext bodyContext) {
            final Widget conversation = AiAgentConversation(
              controller: controller,
              uiContext: uiContext,
            );
            return Padding(
              padding: EdgeInsets.only(
                top: MediaQuery.paddingOf(bodyContext).top,
              ),
              child: sideList
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        SizedBox(
                          width: kAiAgentSessionsColumnWidth,
                          child: AiAgentSessionList(library: library),
                        ),
                        const FushiVerticalDivider(width: 1),
                        Expanded(child: conversation),
                      ],
                    )
                  : conversation,
            );
          },
        ),
      ),
    );
  }
}

/// 对话本体：顶栏（紧凑外壳才有）+ 条目列表 + 输入栏。
class AiAgentConversation extends StatefulWidget {
  const AiAgentConversation({
    required this.controller,
    this.uiContext,
    this.initialPrompt,
    this.compact = false,
    this.onExpand,
    this.onSwitchExecutor,
    this.switchExecutorTooltip,
    this.screenCapture,
    super.key,
  });

  final AiAgentConversationController controller;

  /// 「本地 AI / 远端 AI」切换（紧凑顶栏里的按钮，整页由 [AiAgentPage] 的页头承担）。
  /// [switchExecutorTooltip] 为 null = 不出按钮；[onSwitchExecutor] 为 null = 正在切换。
  final VoidCallback? onSwitchExecutor;
  final String? switchExecutorTooltip;

  /// 打开时所在的页面 / 条目（悬浮球按场景带上，spec §6.4），随每句话注入。
  final AgentUiContext? uiContext;

  /// 打开时就要发出的第一句话（首页 AI 块的输入，见 [openAiAgent]）。挂上树后的
  /// 第一帧取走并按输入框回车同一条路径发出；正在跑一轮时不打断，只把这句话填进
  /// 输入框留给用户自己发。
  final AiAgentInitialPrompt? initialPrompt;

  /// 浮层 / 侧栏：自带一行紧凑顶栏（整页由页头承担标题）。
  final bool compact;

  /// 「展开成整页」；null = 已是整页。
  final VoidCallback? onExpand;

  /// 「附上屏幕」的截取实现；null = 真截屏。只给组件测试换掉用。
  @visibleForTesting
  final AiAgentScreenCapture? screenCapture;

  /// 此刻挂着几个对话界面（浮层 / 侧栏 / 整页）。全局快捷键据此不再叠开第二层
  /// （见 `openAiAgentFromShortcut`）。
  static int get openCount => _openCount;
  static int _openCount = 0;

  @override
  State<AiAgentConversation> createState() => _AiAgentConversationState();
}

class _AiAgentConversationState extends State<AiAgentConversation>
    with StateResourceScope<AiAgentConversation> {
  final TextEditingController _input = TextEditingController();
  final FocusNode _inputFocus = FocusNode(debugLabel: 'ai-agent-input');
  final FushiLatestListController _scroll = FushiLatestListController();

  /// 用户点掉了上下文 chip：这一场不再带页面上下文。
  bool _contextDropped = false;

  /// 这里发过一句话：等对话空下来把焦点还给输入框（忙着时输入框是禁用的）。
  bool _refocusWhenIdle = false;

  /// 正在撤销的条目（按钮转圈、防连点）。
  final Set<String> _undoing = <String>{};

  /// 「附上屏幕文字」（§6.4）：附上的文字只跟下一句走。
  late final AiAgentScreenTextAttachment _screenText =
      AiAgentScreenTextAttachment(
        capture: widget.screenCapture,
        language: () =>
            appOpContext?.appModel.prefsRepo.screenOcrLanguage ??
            kScreenOcrFallbackLanguage,
      );

  AiAgentConversationController get _controller => widget.controller;

  late final ScopedRelease _composerRelease;

  @override
  void initState() {
    super.initState();
    AiAgentConversation._openCount++;
    final AiAgentConversationController controller = _controller;
    listenTo(controller, _onChanged);
    controller.attachComposer(this);
    _composerRelease = onTeardown(() => controller.detachComposer(this));
    final String? prompt = widget.initialPrompt?.take();
    if (prompt != null) _input.text = prompt;
    // 等首帧：回执的提示（没指派提供商的引导等）要用到挂好的 context。先发随带的
    // 第一句，再接别的界面实例留下、还没人取的回执（两边都留在输入框里）。
    // addPostFrameCallback 本身不调度帧，补一次 ensureVisualUpdate。
    schedulePostFrame((Duration _) {
      if (!mounted) return;
      if (prompt != null) _send();
      _collectSendReports();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    AiAgentConversation._openCount--;
    _screenText.dispose();
    _composerRelease.release();
    _input.dispose();
    _inputFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(_collectSendReports);
    if (!_refocusWhenIdle || _controller.busy) return;
    _refocusWhenIdle = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inputFocus.requestFocus();
    });
  }

  AgentUiContext? get _activeContext =>
      _contextDropped ? null : widget.uiContext;

  /// 发一句话：输入框与附件交给控制器（[AiAgentConversationController.submit]），
  /// 这里不等它。没进对话的话由控制器记成回执，[_collectSendReports] 还回输入栏——
  /// 交出它的可能是已经卸载的另一个界面实例（浮层展开成整页）。
  void _send() {
    final String text = _input.text.trim();
    if (text.isEmpty || _controller.busy) return;
    _input.clear();
    _refocusWhenIdle = true;
    // 自己发的一句要看得见，哪怕刚才正往上翻着看。
    _scroll.showLatest(context);
    _controller.submit((
      text: text,
      attachments: _screenText.take(),
    ), context: _activeContext);
  }

  /// 取走控制器里待处理的发送回执（只有最后挂上的那个输入栏取得到）：没进对话的
  /// 一句话连同随它提交的附件还给输入栏（[returnAiAgentDraft]、
  /// [AiAgentScreenTextAttachment.restore]），并按原因给提示；进了对话之后才出错
  /// 的不还回，只提示。
  void _collectSendReports() {
    for (final AiAgentSendReport report in _controller.takeSendReports(this)) {
      final AiAgentSendResult result = report.result;
      if (result.fate.returnsDraft) {
        returnAiAgentDraft(_input, report.draft.text);
        _screenText.restore(report.draft.attachments);
      }
      switch (result.fate) {
        case AiAgentSendFate.noProvider:
          unawaited(_guideToProviderSettings(context));
        case AiAgentSendFate.busy:
          _showAiAgentMessage(context, t.ai_agent_send_busy);
        case AiAgentSendFate.failed:
          _showAiAgentMessage(
            context,
            t.ai_agent_send_failed(reason: '${result.error}'),
          );
        case AiAgentSendFate.entered:
          _showAiAgentMessage(
            context,
            t.ai_agent_send_error_after_entry(reason: '${result.error}'),
          );
        // 停止 / 换对话是用户自己的动作；远端没送到时对话里已有「连不上」的提示。
        case AiAgentSendFate.stopped ||
            AiAgentSendFate.closed ||
            AiAgentSendFate.undelivered ||
            AiAgentSendFate.empty:
          break;
      }
    }
  }

  Future<void> _undo(AgentEntry entry) async {
    if (!_undoing.add(entry.id)) return;
    setState(() {});
    final AgentUndoResult result = await _controller.undoEntry(entry.id);
    _undoing.remove(entry.id);
    if (!mounted) return;
    setState(() {});
    final String? message = switch (result.status) {
      AgentUndoStatus.done => null,
      AgentUndoStatus.superseded => t.ai_agent_superseded,
      AgentUndoStatus.partial => t.ai_agent_undo_partial,
      AgentUndoStatus.failed || AgentUndoStatus.notUndoable =>
        t.ai_agent_undo_failed(reason: result.message ?? result.status.name),
    };
    if (message != null) FushiToast.show(msg: message);
  }

  Future<void> _undoAll() async {
    final List<AgentUndoResult> results = await _controller.undoAll();
    if (!mounted) return;
    final int superseded = results
        .where((AgentUndoResult r) => r.status == AgentUndoStatus.superseded)
        .length;
    final bool partial = results.any(
      (AgentUndoResult r) => r.status == AgentUndoStatus.partial,
    );
    if (superseded > 0) {
      FushiToast.show(msg: t.ai_agent_superseded);
    } else if (partial) {
      FushiToast.show(msg: t.ai_agent_undo_partial);
    }
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<AgentEntry> entries = _controller.entries;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool tight =
            widget.compact && constraints.maxHeight < kAiAgentTightHeight;
        return _conversationColumn(context, tokens, entries, tight: tight);
      },
    );
  }

  Widget _conversationColumn(
    BuildContext context,
    FushiDesignTokens tokens,
    List<AgentEntry> entries, {
    required bool tight,
  }) {
    final bool busy = _controller.busy && !_awaitingUser;
    const Key transcriptKey = ValueKey<String>('ai-agent-transcript');
    final EdgeInsets padding = EdgeInsets.fromLTRB(
      tokens.spacing.page,
      tokens.spacing.gap,
      tokens.spacing.page,
      tokens.spacing.gap,
    );
    return Column(
      children: <Widget>[
        if (widget.compact && !tight) _compactHeader(context),
        if (!widget.compact && _controller.executorLabel != null)
          _executorBar(context),
        if (!widget.compact &&
            (_controller.undoableCount > 0 || _controller.totalTokens > 0))
          _summaryBar(context),
        Expanded(
          child: entries.isEmpty
              // 还没开始说话：引导内容从头看起，不套「停在最新」的列表。
              ? ListView(
                  key: transcriptKey,
                  primary: false,
                  padding: padding,
                  children: <Widget>[
                    _emptyState(context),
                    if (busy) _busyIndicator(tokens),
                  ],
                )
              : FushiLatestList(
                  key: transcriptKey,
                  controller: _scroll,
                  padding: padding,
                  itemCount: entries.length + (busy ? 1 : 0),
                  idAt: (int i) => i < entries.length
                      ? entries[i].id
                      : const ValueKey<String>('ai-agent-busy'),
                  itemBuilder: (BuildContext context, int i) =>
                      i < entries.length
                      ? _entry(context, entries[i])
                      : _busyIndicator(tokens),
                ),
        ),
        _composer(context, tight: tight),
      ],
    );
  }

  Widget _busyIndicator(FushiDesignTokens tokens) => FushiStaggeredEntrance(
    index: 0,
    child: Padding(
      padding: EdgeInsets.only(top: tokens.spacing.gap),
      child: const FushiLinearProgressIndicator(
        key: ValueKey<String>('ai-agent-busy'),
      ),
    ),
  );

  bool get _awaitingUser =>
      _controller.awaitingConfirm || _controller.awaitingChoice;

  Widget _compactHeader(BuildContext context) {
    final int undoable = _controller.undoableCount;
    final String? executor = _controller.executorLabel;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 8, 0),
      child: Row(
        children: <Widget>[
          const FushiIcon(FushiIcons.aiAssistant, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  t.ai_agent_title,
                  style: context.fushiType.titleMediumEmphasized,
                  overflow: TextOverflow.ellipsis,
                ),
                if (executor != null)
                  Text(
                    t.ai_video_acquire_remote_executor(device: executor),
                    key: const ValueKey<String>('ai-agent-executor'),
                    style: Theme.of(context).textTheme.bodySmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                ?_usageText(context, Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
          if (undoable > 0)
            FushiTextButton(
              key: const ValueKey<String>('ai-agent-undo-all'),
              onPressed: () => unawaited(_undoAll()),
              child: Text(t.ai_agent_undo_all(n: '$undoable')),
            ),
          if (widget.switchExecutorTooltip != null)
            FushiIconButtonControl(
              key: kAiAgentExecutorSwitchKey,
              tooltip: widget.switchExecutorTooltip,
              onPressed: _controller.busy ? null : widget.onSwitchExecutor,
              icon: const FushiIcon(FushiIcons.devices),
            ),
          ?_sessionsButton(context),
          FushiIconButtonControl(
            key: const ValueKey<String>('ai-agent-new-session'),
            tooltip: t.ai_agent_new_session,
            onPressed: _controller.busy
                ? null
                : () => unawaited(_controller.newSession()),
            icon: const FushiIcon(FushiIcons.add),
          ),
          if (widget.onExpand != null)
            FushiIconButtonControl(
              key: const ValueKey<String>('ai-agent-expand'),
              tooltip: t.ai_agent_expand,
              onPressed: widget.onExpand,
              icon: const FushiIcon(FushiIcons.openInNew),
            ),
        ],
      ),
    );
  }

  /// 浮层 / 侧栏顶栏的「会话」按钮：弹出会话列表（执行设备没有会话历史时不出现）。
  Widget? _sessionsButton(BuildContext context) {
    final AiAgentSessionLibrary? library = _controller.sessionLibrary;
    if (library == null) return null;
    return FushiIconButtonControl(
      key: kAiAgentSessionsButtonKey,
      tooltip: t.ai_agent_sessions_title,
      onPressed: () => unawaited(showAiAgentSessionsSheet(context, library)),
      icon: const FushiIcon(FushiIcons.history),
    );
  }

  /// 整页：远端执行时在顶部写明「在 <设备> 上执行」。
  Widget _executorBar(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page,
        tokens.spacing.gap,
        tokens.spacing.page,
        0,
      ),
      child: Text(
        t.ai_video_acquire_remote_executor(
          device: _controller.executorLabel ?? '',
        ),
        key: const ValueKey<String>('ai-agent-executor'),
        style: Theme.of(context).textTheme.bodyMedium,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  /// 整页顶部：本场改动数 + 用量 / 费用，「全部撤销」与「新对话」。
  Widget _summaryBar(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final int undoable = _controller.undoableCount;
    final TextStyle? style = Theme.of(context).textTheme.bodyMedium;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page,
        tokens.spacing.gap,
        tokens.spacing.page,
        0,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (undoable > 0)
                  Text(
                    t.ai_agent_session_summary(n: '$undoable'),
                    style: style,
                  ),
                ?_usageText(context, style),
              ],
            ),
          ),
          if (undoable > 0)
            FushiTextButton(
              key: const ValueKey<String>('ai-agent-undo-all'),
              onPressed: () => unawaited(_undoAll()),
              child: Text(t.ai_agent_undo_all(n: '$undoable')),
            ),
          FushiIconButtonControl(
            key: const ValueKey<String>('ai-agent-new-session'),
            tooltip: t.ai_agent_new_session,
            onPressed: _controller.busy
                ? null
                : () => unawaited(_controller.newSession()),
            icon: const FushiIcon(FushiIcons.add),
          ),
        ],
      ),
    );
  }

  /// 本场用量：「12,345 tokens · 约 $0.0123」，悬停 / 长按看输入 / 输出 / 缓存分项。
  /// 还没发过请求时为 null。费用只在执行设备的提供商填了单价时出现。
  Widget? _usageText(BuildContext context, TextStyle? style) {
    final int total = _controller.totalTokens;
    if (total <= 0) return null;
    final String locale = Intl.getCurrentLocale();
    final NumberFormat count = NumberFormat.decimalPattern(locale);
    final AiChatUsage usage = _controller.usage;
    final List<String> parts = <String>[
      t.ai_agent_tokens(n: count.format(total)),
      for (final MapEntry<String, double> cost in _controller.cost.entries)
        t.ai_agent_cost(
          amount: NumberFormat.simpleCurrency(
            locale: locale,
            name: cost.key,
            // 一场对话常常不到一分钱：小额多留几位，不显示成 $0.00。
            decimalDigits: cost.value < 1 ? 4 : 2,
          ).format(cost.value),
        ),
    ];
    return FushiTooltip(
      message: t.ai_agent_usage_breakdown(
        input: count.format(usage.inputTokens ?? 0),
        output: count.format(usage.outputTokens ?? 0),
        cacheRead: count.format(usage.cacheReadTokens ?? 0),
        cacheWrite: count.format(usage.cacheWriteTokens ?? 0),
      ),
      child: Text(
        parts.join(' · '),
        key: const ValueKey<String>('ai-agent-usage'),
        style: style?.copyWith(color: fushiNeutralSecondaryForeground(context)),
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _emptyState(BuildContext context) {
    return FushiStaggeredEntrance(
      index: 0,
      child: Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const FushiListLeadingIcon(
                  FushiIcons.ai,
                  shape: FushiLeadingShape.cookie,
                  tone: FushiCardTone.primary,
                  size: 48,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    t.ai_agent_empty_title,
                    style: context.fushiType.titleLargeEmphasized,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _entry(BuildContext context, AgentEntry entry) => switch (entry.kind) {
    AgentEntryKind.user => _bubble(
      context,
      entry.text,
      fromUser: true,
      withImage: entry.imageCount > 0,
    ),
    // 会话只在一轮回复收完后才落 assistant 条目，这里的都是完整回复。
    AgentEntryKind.assistant => _bubble(
      context,
      entry.text,
      fromUser: false,
      footer: _copyReplyButton(entry),
    ),
    AgentEntryKind.toolCall => _toolCard(context, entry),
    AgentEntryKind.confirm => _confirmCard(context, entry),
    AgentEntryKind.choice => _choiceCard(context, entry),
    AgentEntryKind.notice => _notice(context, entry),
  };

  /// 聊天气泡（与「AI 下视频」同一套配色：MD3 primaryContainer / surfaceContainerHigh，
  /// Apple 强调色 / secondaryFill，墨水屏描边）。模型的回复按 Markdown 渲染（模型
  /// 几乎都用 `**粗体**` / 列表 / 引用排版），用户自己说的话原样显示。
  Widget _bubble(
    BuildContext context,
    String text, {
    required bool fromUser,
    bool withImage = false,
    Widget? footer,
  }) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    final FushiChatColors colors = FushiChatColors.of(context);
    final Color fill = fromUser ? colors.userBubble : colors.neutralFill;
    final Color foreground = fromUser
        ? colors.onUserBubble
        : colors.onNeutralFill;
    const Radius big = Radius.circular(22);
    const Radius tail = Radius.circular(6);
    final Widget bubble = Align(
      alignment: fromUser
          ? AlignmentDirectional.centerEnd
          : AlignmentDirectional.centerStart,
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadiusDirectional.only(
                topStart: big,
                topEnd: big,
                bottomStart: fromUser ? big : tail,
                bottomEnd: fromUser ? tail : big,
              ),
              border: eink ? Border.all(color: scheme.onSurface) : null,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              child: fromUser
                  ? _userText(context, text, foreground, withImage)
                  : AiAgentMarkdown(text: text, color: foreground),
            ),
          ),
        ),
      ),
    );
    return FushiStaggeredEntrance(
      index: 0,
      child: footer == null
          ? bubble
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[bubble, footer],
            ),
    );
  }

  /// 回复下面的「复制回复」：复制模型给的原文（Markdown），标题、列表、换行都在。
  Widget _copyReplyButton(AgentEntry entry) => FushiIconButton(
    key: ValueKey<String>('ai-agent-copy-${entry.id}'),
    icon: FushiIcons.copy,
    size: 18,
    tooltip: t.ai_agent_reply_copy,
    padTouchTarget: true,
    enabledColor: fushiNeutralSecondaryForeground(context),
    onTap: () async {
      await Clipboard.setData(ClipboardData(text: entry.text));
      FushiToast.show(msg: t.ai_agent_reply_copied);
    },
  );

  Widget _userText(
    BuildContext context,
    String text,
    Color foreground,
    bool withImage,
  ) {
    final TextTheme theme = Theme.of(context).textTheme;
    final Widget body = FushiSelectableText(
      text,
      style: theme.bodyLarge?.copyWith(color: foreground, height: 1.35),
    );
    if (!withImage) return body;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            FushiIcon(FushiIcons.image, size: 14, color: foreground),
            const SizedBox(width: 4),
            Text(
              t.ai_agent_message_image_attached,
              style: theme.labelMedium?.copyWith(color: foreground),
            ),
          ],
        ),
        const SizedBox(height: 2),
        body,
      ],
    );
  }

  /// 一次工具调用：图标 + 操作 id + 状态 / 改前改后；可撤销的带「撤销」。
  Widget _toolCard(BuildContext context, AgentEntry entry) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    final (IconData icon, Color color) = switch (entry.status) {
      AgentEntryStatus.running => (FushiIcons.sync, scheme.primary),
      AgentEntryStatus.done => (FushiIcons.check, scheme.primary),
      AgentEntryStatus.undone ||
      AgentEntryStatus.superseded => (FushiIcons.undo, scheme.outline),
      AgentEntryStatus.declined => (FushiIcons.close, scheme.outline),
      _ => (FushiIcons.error, scheme.error),
    };
    final String status = switch (entry.status) {
      AgentEntryStatus.running => t.ai_agent_tool_running,
      AgentEntryStatus.undone => t.ai_agent_undone,
      AgentEntryStatus.superseded => t.ai_agent_superseded,
      AgentEntryStatus.declined => t.ai_agent_tool_declined,
      AgentEntryStatus.failed
          when entry.errorCode == AgentStopCode.interrupted =>
        t.ai_agent_tool_interrupted,
      AgentEntryStatus.failed => t.ai_agent_tool_failed(
        code: entry.errorCode ?? '',
      ),
      _ =>
        entry.before != null || entry.after != null
            ? '${entry.before ?? '∅'} → ${entry.after ?? '∅'}'
            : '',
    };
    final bool undoing = _undoing.contains(entry.id);
    final bool taskRunning = entry.taskState == 'running';
    return FushiStaggeredEntrance(
      index: 0,
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: FushiCard(
          key: ValueKey<String>('ai-agent-tool-${entry.id}'),
          padding: const EdgeInsetsDirectional.fromSTEB(12, 8, 4, 8),
          pressScale: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  FushiIcon(icon, size: 18, color: color),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          entry.toolName ?? '',
                          style: text.labelLarge,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (status.isNotEmpty)
                          Text(
                            status,
                            style: text.bodySmall,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                  if (entry.resultPreview != null || entry.arguments.isNotEmpty)
                    FushiIconButtonControl(
                      tooltip: t.ai_agent_details,
                      onPressed: () => unawaited(_showDetails(context, entry)),
                      icon: const FushiIcon(FushiIcons.info, size: 18),
                    ),
                  if (entry.canUndo)
                    FushiTextButton(
                      key: ValueKey<String>('ai-agent-undo-${entry.id}'),
                      onPressed: undoing ? null : () => unawaited(_undo(entry)),
                      child: Text(t.ai_agent_undo),
                    ),
                ],
              ),
              // 长任务还在跑：卡片底部一条不定进度条，结束后自动续一轮（spec §6.1）。
              FushiAnimatedSize(
                duration: fushiMotionDuration(context, FushiMotion.short),
                curve: FushiMotion.standard,
                child: taskRunning
                    ? Padding(
                        padding: const EdgeInsetsDirectional.only(
                          top: 6,
                          end: 8,
                        ),
                        child: FushiLinearProgressIndicator(
                          key: ValueKey<String>('ai-agent-task-${entry.id}'),
                        ),
                      )
                    : const SizedBox(width: double.infinity),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showDetails(BuildContext context, AgentEntry entry) {
    const JsonEncoder pretty = JsonEncoder.withIndent('  ');
    return adaptiveModalSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: FushiSelectableText(
            '${entry.toolName}\n\n'
            '${pretty.convert(entry.arguments)}'
            '${entry.resultPreview == null ? '' : '\n\n${entry.resultPreview}'}',
            style: Theme.of(
              sheetContext,
            ).textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
          ),
        ),
      ),
    );
  }

  /// 确认卡片：写清后果，只有用户点了「执行」运行时才注入表态参数。
  Widget _confirmCard(BuildContext context, AgentEntry entry) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    final bool install = _kExtensionInstallOp.hasMatch(entry.toolName ?? '');
    // 联网搜索（web.search / web.read）的首次确认：写明发给哪个后端、同意后记住。
    final bool webSearch = kAgentWebSearchOp.hasMatch(entry.toolName ?? '');
    final bool irreversible = entry.risk == AgentToolRisk.irreversible;
    final bool pending =
        entry.status == AgentEntryStatus.pending &&
        _controller.awaitingConfirm &&
        identical(_lastPending(AgentEntryKind.confirm), entry);
    return FushiStaggeredEntrance(
      index: 0,
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: FushiCard(
          key: ValueKey<String>('ai-agent-confirm-${entry.id}'),
          pressScale: false,
          tone: FushiCardTone.primary,
          borderColor: irreversible ? scheme.error : null,
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                install
                    ? t.ai_agent_confirm_install_title
                    : webSearch
                    ? t.ai_agent_web_search_consent_title
                    : t.ai_agent_confirm_title,
                style: text.titleSmall,
              ),
              const SizedBox(height: 6),
              Text(entry.toolName ?? '', style: text.labelLarge),
              for (final MapEntry<String, Object?> arg
                  in entry.arguments.entries)
                // 不截断：用户批准的就是这里写的，路径 / 启动参数藏掉一截等于没看过。
                Text(
                  '${arg.key}: ${arg.value is String ? arg.value : jsonEncode(arg.value)}',
                  style: text.bodySmall,
                ),
              const SizedBox(height: 6),
              Text(
                webSearch
                    ? t.ai_agent_web_search_consent_body(
                        backend: _agentWebSearchBackendName(),
                      )
                    : irreversible
                    ? t.ai_agent_confirm_irreversible
                    : t.ai_agent_confirm_undoable,
                style: text.bodySmall?.copyWith(
                  color: irreversible ? scheme.error : null,
                ),
              ),
              const SizedBox(height: 8),
              if (pending)
                Wrap(
                  spacing: 8,
                  children: <Widget>[
                    FushiFilledButton(
                      key: const ValueKey<String>('ai-agent-confirm-approve'),
                      onPressed: () =>
                          _controller.answerConfirm(true, entryId: entry.id),
                      child: Text(t.ai_agent_confirm_approve),
                    ),
                    FushiTextButton(
                      key: const ValueKey<String>('ai-agent-confirm-decline'),
                      onPressed: () =>
                          _controller.answerConfirm(false, entryId: entry.id),
                      child: Text(t.ai_agent_confirm_decline),
                    ),
                  ],
                )
              else
                Text(
                  entry.status == AgentEntryStatus.approved
                      ? t.ai_agent_confirm_approved
                      : entry.errorCode == AgentStopCode.interrupted
                      ? t.ai_agent_confirm_interrupted
                      : t.ai_agent_confirm_declined,
                  style: text.labelMedium,
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 候选卡片（`ui.ask_choice`）：用户点选比模型猜更可靠（spec §6.2）。
  Widget _choiceCard(BuildContext context, AgentEntry entry) {
    final TextTheme text = Theme.of(context).textTheme;
    final bool pending =
        entry.status == AgentEntryStatus.pending &&
        _controller.awaitingChoice &&
        identical(_lastPending(AgentEntryKind.choice), entry);
    String labelOf(String? id) {
      for (final AgentChoiceOption o in entry.options) {
        if (o.id == id) return o.label;
      }
      return id ?? '';
    }

    return FushiStaggeredEntrance(
      index: 0,
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (entry.text.isNotEmpty)
              _bubble(context, entry.text, fromUser: false),
            const SizedBox(height: 6),
            if (pending)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  // 选项是整行可换行的条目而不是 chip：chip 只排一行，字幕文件名、
                  // 作品名这类长标签会被裁掉右半截、看不出区别。
                  for (final AgentChoiceOption option in entry.options)
                    _AgentChoiceOptionTile(
                      key: ValueKey<String>('ai-agent-choice-${option.id}'),
                      option: option,
                      onPressed: () => _controller.answerChoice(
                        option.id,
                        entryId: entry.id,
                      ),
                    ),
                  FushiActionChipControl(
                    key: const ValueKey<String>('ai-agent-choice-cancel'),
                    avatar: const FushiIcon(FushiIcons.close, size: 16),
                    label: Text(t.ai_agent_choice_cancel),
                    onPressed: () =>
                        _controller.answerChoice(null, entryId: entry.id),
                  ),
                ],
              )
            else
              Text(
                entry.errorCode == AgentStopCode.interrupted
                    ? t.ai_agent_confirm_interrupted
                    : entry.selected == null
                    ? t.ai_agent_choice_cancel
                    : t.ai_agent_choice_picked(label: labelOf(entry.selected)),
                style: text.labelMedium,
              ),
          ],
        ),
      ),
    );
  }

  AgentEntry? _lastPending(AgentEntryKind kind) {
    final List<AgentEntry> entries = _controller.entries;
    for (int i = entries.length - 1; i >= 0; i--) {
      if (entries[i].kind == kind) return entries[i];
    }
    return null;
  }

  Widget _notice(BuildContext context, AgentEntry entry) {
    final String message = switch (entry.errorCode) {
      AgentStopCode.toolLimit => t.ai_agent_stop_tool_limit,
      AgentStopCode.repeatedFailure => t.ai_agent_stop_repeated_failure,
      AgentStopCode.tokenBudget => t.ai_agent_stop_token_budget,
      AgentStopCode.llmError => t.ai_agent_stop_llm_error(
        reason: aiFailureText(entry.text),
      ),
      AgentStopCode.cancelled => t.ai_agent_stop_cancelled,
      AgentStopCode.replyTruncated => t.ai_agent_reply_truncated,
      kAiAgentRemoteUnavailableCode => t.ai_agent_remote_lost,
      AgentStopCode.taskFinished =>
        entry.status == AgentEntryStatus.done
            ? t.ai_agent_task_done(
                op: entry.toolName ?? '',
                summary: entry.text,
              )
            : t.ai_agent_task_failed(
                op: entry.toolName ?? '',
                summary: entry.text,
              ),
      _ => entry.text,
    };
    return FushiStaggeredEntrance(
      index: 0,
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Center(
          child: Text(
            message,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.outline,
            ),
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }

  /// 输入栏（上下文 chip + 输入框 + 发送 / 停止）。
  ///
  /// MD3 下是**一层**悬浮面板：chip、输入框、按钮都直接放在面板上，输入框不再另套
  /// 一层不同底色的圆角框（面板套面板显得臃肿），按钮贴底对齐（多行输入时不悬在
  /// 中间）。Apple / 墨水屏没有外层面板，输入框自己带底色 / 描边。
  Widget _composer(BuildContext context, {bool tight = false}) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final _ComposerStyle composerStyle = _ComposerStyle.of(context);
    final bool busy = _controller.busy;
    final bool acceptsImages = _controller.acceptsImages;
    final AgentUiContext? uiContext = _activeContext;
    final String? contextTitle =
        uiContext?.itemTitle ?? _contextPageLabel(uiContext?.page);
    final Widget field = FushiTextFieldControl(
      key: const ValueKey<String>('ai-agent-input'),
      controller: _input,
      focusNode: _inputFocus,
      enabled: !busy,
      autofocus: true,
      minLines: 1,
      maxLines: 4,
      textInputAction: TextInputAction.send,
      onSubmitted: (_) => _send(),
      style: Theme.of(context).textTheme.bodyLarge,
      decoration: InputDecoration(
        hintText: t.ai_agent_input_hint,
        // 提示语只占一行：默认跟随 maxLines（4），输入框一变窄（紧凑排版里与
        // 上下文 chip 同行）提示语就折成多行把输入栏撑高、挤掉对话区。
        hintMaxLines: 1,
        // 各状态都关掉描边：只写 border 时主题的 focused / enabled 描边照样画，
        // 聚焦后悬浮面板里又框出一圈强调色框（用户 2026-11-16「很丑」截图）。
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        disabledBorder: InputBorder.none,
        filled: false,
        isDense: true,
        // 单行时输入框与右侧 48dp 按钮等高（12 + 24 行高 + 12）：输入行按底边对齐
        // （多行时按钮贴底），高度不一致时单行提示语就偏离按钮的中线（用户
        // 2026-11-16「输入框没居中」）。
        contentPadding: EdgeInsets.symmetric(
          horizontal: composerStyle.fieldHorizontalPadding,
          vertical: 12,
        ),
      ),
    );
    // 这条消息要带的页面上下文。点掉 = 这一场不再带上下文（唯一的查看 / 移除
    // 入口，紧凑排版里也不能藏）。
    final Widget? contextChip = contextTitle == null
        ? null
        : FushiInputChip(
            key: const ValueKey<String>('ai-agent-context-chip'),
            label: Text(
              t.ai_agent_context_chip(title: contextTitle),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            // 紧凑排版里 chip 与输入框同行：不额外撑 48dp 触控外框，免得把输入行
            // 撑高、再挤掉对话区。
            dense: tight,
            onDeleted: () => setState(() => _contextDropped = true),
          );
    Widget buildRow(double? tightWidth) => Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: <Widget>[
        // 浮层 / 侧栏才有：截图时把面板藏掉就露出下面的页面；整页外壳下面也是
        // 不透明路由，截不到别的。
        if (widget.compact &&
            (screenTextCaptureSupported || acceptsImages)) ...<Widget>[
          AiAgentScreenTextButton(
            attachment: _screenText,
            enabled: !busy,
            keepImage: acceptsImages,
          ),
          SizedBox(width: composerStyle.gapAfterScreenButton(tokens)),
        ] else
          SizedBox(width: composerStyle.leadingInset),
        // 紧凑排版没有 chip 行：上下文 chip 与屏幕附件 chip 收进输入行左侧一条，
        // 最多占行宽的 [kAiAgentTightAttachmentWidthFactor]，上下文标题省略号截断，
        // 删除键始终可见。
        if (tightWidth != null)
          ConstrainedBox(
            key: const ValueKey<String>('ai-agent-inline-attachments'),
            constraints: BoxConstraints(
              maxWidth: tightWidth * kAiAgentTightAttachmentWidthFactor,
            ),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (contextChip != null) Flexible(child: contextChip),
                  AiAgentScreenTextChip(attachment: _screenText),
                ],
              ),
            ),
          ),
        Expanded(child: composerStyle.fieldShell(context, field)),
        SizedBox(width: composerStyle.gapBeforeAction(tokens)),
        // 交出去的话还在准备 / 排队时也给「停止」：停掉它，话回到输入框。
        if (busy)
          FushiIconButtonControl(
            key: const ValueKey<String>('ai-agent-stop'),
            tooltip: t.ai_agent_stop,
            onPressed: _controller.cancel,
            icon: const FushiIcon(FushiIcons.stop),
          )
        else
          // 色调填充：纯主色实心在浅色悬浮面板上过于刺眼（用户 2026-11-16）。
          FushiIconButtonControl.filledTonal(
            key: const ValueKey<String>('ai-agent-send'),
            tooltip: t.ai_agent_send,
            onPressed: _send,
            icon: FushiIcon(fushiSendIcon(context)),
          ),
      ],
    );
    // 两种排法共用同一个 LayoutBuilder → Row 结构：键盘弹起正是切进紧凑排版的
    // 时刻，若外层结构随之变化，输入框会被重建、丢焦点收键盘。
    final Widget row = LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) =>
          buildRow(tight ? constraints.maxWidth : null),
    );
    final Widget body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: composerStyle.chipRowPadding,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              if (!tight) AiAgentScreenTextChip(attachment: _screenText),
              if (contextChip != null && !tight)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2, left: 4),
                  child: contextChip,
                ),
            ],
          ),
        ),
        // 与上方 chip 行的 4 顶距对称：没有 chip 时单行输入才落在面板正中
        // （用户 2026-11-16「还是不居中」：上空比下空多 4）。
        Padding(
          padding: EdgeInsets.only(bottom: composerStyle.rowBottomInset),
          child: row,
        ),
      ],
    );
    final EdgeInsets outer = EdgeInsets.fromLTRB(
      tokens.spacing.page,
      tokens.spacing.gap,
      tokens.spacing.page,
      tokens.spacing.gap + bottomSafeInsetOf(context),
    );
    return Padding(padding: outer, child: composerStyle.frame(context, body));
  }

  /// 上下文 chip 里的页面名：库页页头「问 AI」给的是内部页面键，换成用户看得懂
  /// 的页面标题；认不出的键原样显示。
  static String? _contextPageLabel(String? page) => switch (page) {
    null => null,
    'books' => t.books,
    'manga_library' => t.manga_library,
    'video_library' => t.nav_video,
    'games_library' => t.nav_game,
    final String other => other,
  };
}

/// 模型回复的 Markdown 渲染（粗体 / 列表 / 引用 / 代码 / 链接）。可跨段选中复制；
/// 链接在外部浏览器打开。字号、行高与用户气泡一致，颜色跟随气泡前景色。
class AiAgentMarkdown extends StatelessWidget {
  const AiAgentMarkdown({required this.text, required this.color, super.key});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final TextTheme theme = Theme.of(context).textTheme;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextStyle? body = theme.bodyLarge?.copyWith(
      color: color,
      height: 1.35,
    );
    return FushiMarkdownBody(
      data: text,
      onTapLink: (String _, String? href, String _) {
        final Uri? uri = href == null ? null : Uri.tryParse(href);
        if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
          return;
        }
        unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
      },
      // 只给要改的样式：flutter_markdown 自己把它并到回退样式表上（回退样式表
      // 读的是 LegacyDesignCompatibility 桥出来的旧主题），这里不必碰旧 SDK 类型。
      styleSheet: MarkdownStyleSheet(
        p: body,
        listBullet: body,
        strong: const TextStyle(fontWeight: FontWeight.w700),
        em: const TextStyle(fontStyle: FontStyle.italic),
        a: TextStyle(color: color, decoration: TextDecoration.underline),
        h1: theme.titleLarge?.copyWith(color: color),
        h2: theme.titleMedium?.copyWith(color: color),
        h3: theme.titleSmall?.copyWith(color: color),
        code: theme.bodyMedium?.copyWith(
          color: color,
          fontFamily: 'monospace',
          backgroundColor: scheme.surfaceContainerHighest,
        ),
        codeblockDecoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: FushiBorderRadius.card,
        ),
        blockquote: body,
        blockquoteDecoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: scheme.outlineVariant, width: 3),
          ),
        ),
        blockquotePadding: const EdgeInsets.only(left: 10),
        pPadding: EdgeInsets.zero,
        blockSpacing: 8,
      ),
    );
  }
}

/// 候选卡里的一个选项：整行宽、标签与说明完整换行**不截断**（文件名之间常只差
/// 结尾几个字，截掉就分不清；超长无空格的串按字符折行，不会横向溢出）。
class _AgentChoiceOptionTile extends StatelessWidget {
  const _AgentChoiceOptionTile({
    required this.option,
    required this.onPressed,
    super.key,
  });

  final AgentChoiceOption option;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final TextTheme text = Theme.of(context).textTheme;
    final bool eink = isEinkTheme(context);
    final FushiChatColors colors = FushiChatColors.of(context);
    final Color fill = colors.neutralFill;
    final Color foreground = colors.onNeutralFill;
    final String? detail = option.detail;
    const BorderRadius radius = FushiM3eShape.cardRadius;
    final Widget content = ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: 48,
        minWidth: double.infinity,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              option.label,
              style: text.bodyMedium?.copyWith(color: foreground),
            ),
            if (detail != null && detail.isNotEmpty)
              Text(
                detail,
                style: text.labelSmall?.copyWith(
                  color: FushiRoleColors.of(context).secondaryLabel,
                ),
              ),
          ],
        ),
      ),
    );
    return FushiSkinSwitch(
      // Apple：实色圆角按钮，按下变淡、悬停加深（对话内容层，不套玻璃）。
      apple: (BuildContext context) => FushiPlainButton(
        onPressed: onPressed,
        borderRadius: FushiAppleRadii.of(context).popoverRadius,
        fill: fill,
        child: content,
      ),
      material: (BuildContext context) => FushiPressScale(
        child: Material(
          color: fill,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: eink ? BorderSide(color: scheme.outline) : BorderSide.none,
          ),
          child: InkWell(
            borderRadius: radius,
            onTap: onPressed,
            child: content,
          ),
        ),
      ),
    );
  }
}

/// 输入栏的样式契约：MD3（非墨水屏）是一层悬浮面板；Apple / 墨水屏没有外层面板
/// （输入框自己带底色 / 描边）。
@immutable
class _ComposerStyle implements FushiSkinStyle {
  const _ComposerStyle({required bool floatingPanel}) : _panel = floatingPanel;

  factory _ComposerStyle.of(BuildContext context) =>
      fushiStyleBySkin<_ComposerStyle>(
        context,
        material: () => _ComposerStyle(floatingPanel: !isEinkTheme(context)),
        apple: () => const _ComposerStyle(floatingPanel: false),
      );

  /// 输入栏外有一层悬浮面板（chip、输入框、按钮都直接放在面板上）。只在契约
  /// 内部决定排版，调用方取下面的度量与外框。
  final bool _panel;

  /// 输入框文字左右内边距。
  double get fieldHorizontalPadding => _panel ? 8 : 20;

  /// 屏幕附件按钮之后的间距（面板里按钮直接挨着输入框）。
  double gapAfterScreenButton(FushiDesignTokens tokens) =>
      _panel ? 0 : tokens.spacing.gap / 2;

  /// 没有屏幕附件按钮时输入行的起始缩进。
  double get leadingInset => _panel ? 12 : 0;

  /// 输入框与发送 / 停止按钮的间距。
  double gapBeforeAction(FushiDesignTokens tokens) =>
      _panel ? 4 : tokens.spacing.gap;

  /// chip 行的内边距。
  EdgeInsets get chipRowPadding =>
      _panel ? const EdgeInsets.fromLTRB(6, 4, 6, 0) : EdgeInsets.zero;

  /// 输入行下方留白（与 chip 行的 4 顶距对称，单行输入落在面板正中）。
  double get rowBottomInset => _panel ? 4 : 0;

  /// 输入框外壳：面板里不另套框；没有面板时输入框自带底色 / 描边（墨水屏纸色
  /// 底 + 正文色描边）。
  Widget fieldShell(BuildContext context, Widget field) {
    if (_panel) return field;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool eink = isEinkTheme(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: eink ? scheme.surface : scheme.surfaceContainerHigh,
        borderRadius: FushiBorderRadius.dialog,
        border: eink ? Border.all(color: scheme.onSurface) : null,
      ),
      child: field,
    );
  }

  /// 整条输入栏的外框：悬浮面板（level 投影的大圆角块）或不加框。
  Widget frame(BuildContext context, Widget body) {
    if (!_panel) return body;
    return DecoratedBox(
      decoration: fushiFloatingPillDecoration(
        context,
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        shape: const RoundedRectangleBorder(
          borderRadius: FushiBorderRadius.dialog,
        ),
      ),
      child: Padding(padding: const EdgeInsets.all(4), child: body),
    );
  }
}
