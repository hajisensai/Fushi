import 'dart:async';
import 'dart:collection';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ai/mcp/ai_mcp_tool_host.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 外部 AI 等用户点头的上限：超时按拒绝处理，弹窗自行关闭（不让一个没人看的
/// 弹窗把后面的确认全堵住）。
const Duration kExternalAiConfirmTimeout = Duration(minutes: 2);

/// 确认弹窗一个接一个出（并发的外部调用排队，不叠弹窗）：等着的与正在弹的。
///
/// 存的是「还没跑的弹窗」，不是一条接一条的 Future：Future 完成后按创建它的那次调用的 zone
/// 通知下一个，前一次调用的 zone 不再转了，后面的就永远等下去。
final Queue<Future<void> Function()> _waiting =
    Queue<Future<void> Function()>();
bool _showing = false;

void _showNext() {
  if (_showing || _waiting.isEmpty) return;
  _showing = true;
  unawaited(
    _waiting.removeFirst()().whenComplete(() {
      _showing = false;
      _showNext();
    }),
  );
}

/// 外部 AI 的请求要用户点头时的唯一流程：排队 → 把主窗口带到前台 → 在 app 内弹确认。
///
/// 弹窗由 app 自己画、只在本机界面上点；发起方拿不到这个按钮，也没有参数可以代答。发起方
/// 取消了（[cancellation]）：还在排队的立即以 [AiMcpConfirmOutcome.cancelled] 结束、轮到时
/// 不再弹；已弹出的关掉。[stillNeeded]：轮到时前一个弹窗可能已经把这件事定下了，不用再问的
/// 回 [AiMcpConfirmOutcome.approved]。
Future<AiMcpConfirmOutcome> confirmForExternalAi(
  OpContext context, {
  required McpCancellation cancellation,
  required Future<AiMcpConfirmOutcome> Function(BuildContext ui) show,
  bool Function()? stillNeeded,
}) => enqueueExternalAiConfirm(cancellation, () async {
  // 排队期间被取消的不再把窗口拉到前台。
  if (cancellation.isCancelled) return AiMcpConfirmOutcome.cancelled;
  if (!(stillNeeded?.call() ?? true)) return AiMcpConfirmOutcome.approved;
  await context.focusMainWindow();
  final BuildContext? ui = context.navigator?.context;
  if (ui == null || !ui.mounted) return AiMcpConfirmOutcome.unavailable;
  return show(ui);
});

/// 确认排队（单独暴露给测试）：[show] 一个接一个跑；排队期间被取消的直接以
/// [AiMcpConfirmOutcome.cancelled] 结束，轮到时不调 [show]。
Future<AiMcpConfirmOutcome> enqueueExternalAiConfirm(
  McpCancellation cancellation,
  Future<AiMcpConfirmOutcome> Function() show,
) {
  final Completer<AiMcpConfirmOutcome> done = Completer<AiMcpConfirmOutcome>();
  unawaited(
    cancellation.whenCancelled.then((_) {
      if (!done.isCompleted) done.complete(AiMcpConfirmOutcome.cancelled);
    }),
  );
  // 轮到时可能是在前一次调用的 zone 里被叫起来的：绑回自己的 zone。
  _waiting.add(
    Zone.current.bindCallback(() async {
      if (done.isCompleted) return;
      try {
        final AiMcpConfirmOutcome outcome = await show();
        if (!done.isCompleted) done.complete(outcome);
      } on Object catch (error, stack) {
        if (!done.isCompleted) done.completeError(error, stack);
      }
    }),
  );
  _showNext();
  return done.future;
}

/// 在 [ui] 所在的 Navigator 上弹确认，等到用户回答、超时或发起方取消（后两种弹窗自己
/// 关掉）。对话框外壳是分设计系统的公共组件，[content] 只有文字。
Future<AiMcpConfirmOutcome> showExternalAiConfirmDialog(
  BuildContext ui, {
  required McpCancellation cancellation,
  required String title,
  required String confirmLabel,
  required String cancelLabel,
  required WidgetBuilder content,
  bool destructive = false,
  Duration timeout = kExternalAiConfirmTimeout,
}) {
  if (cancellation.isCancelled) {
    return Future<AiMcpConfirmOutcome>.value(AiMcpConfirmOutcome.cancelled);
  }
  bool expired = false;
  final Future<bool> answer = showFushiConfirmDialog(
    context: ui,
    title: title,
    icon: FushiIcons.aiAssistant,
    destructive: destructive,
    barrierDismissible: false,
    // 留一个停顿：别让一次手滑的 Enter 替用户同意外部请求。
    confirmDelay: const Duration(seconds: 2),
    confirmLabel: confirmLabel,
    cancelLabel: cancelLabel,
    content: _ExternalAiConfirmContent(
      cancellation: cancellation,
      timeout: timeout,
      onExpired: () => expired = true,
      builder: content,
    ),
  );
  return Future.any<AiMcpConfirmOutcome>(<Future<AiMcpConfirmOutcome>>[
    answer.then(
      (bool approved) => cancellation.isCancelled
          // 弹窗因取消被关（pop(false)）：结论是取消，不是用户拒绝。
          ? AiMcpConfirmOutcome.cancelled
          : approved
          ? AiMcpConfirmOutcome.approved
          : expired
          ? AiMcpConfirmOutcome.expired
          : AiMcpConfirmOutcome.declined,
    ),
    cancellation.whenCancelled.then((_) => AiMcpConfirmOutcome.cancelled),
    // 弹窗自己到点会关；页面被整个拆掉、关不成时这里兜住结论。
    Future<AiMcpConfirmOutcome>.delayed(
      timeout + const Duration(seconds: 1),
      () => AiMcpConfirmOutcome.expired,
    ),
  ]);
}

class _ExternalAiConfirmContent extends StatefulWidget {
  const _ExternalAiConfirmContent({
    required this.cancellation,
    required this.timeout,
    required this.onExpired,
    required this.builder,
  });

  final McpCancellation cancellation;
  final Duration timeout;
  final VoidCallback onExpired;
  final WidgetBuilder builder;

  @override
  State<_ExternalAiConfirmContent> createState() =>
      _ExternalAiConfirmContentState();
}

class _ExternalAiConfirmContentState extends State<_ExternalAiConfirmContent>
    with StateResourceScope<_ExternalAiConfirmContent> {
  @override
  void initState() {
    super.initState();
    ownTimer(
      Timer(widget.timeout, () {
        widget.onExpired();
        _close();
      }),
    );
    unawaited(widget.cancellation.whenCancelled.then((_) => _close()));
  }

  /// 到点或发起方取消：关掉这个弹窗。被别的路由盖住时直接把它从栈里摘掉——结论已经定了，
  /// 之后再点它的「同意」什么都不会发生，不能留在那里。
  void _close() {
    if (!mounted) return;
    final ModalRoute<Object?>? route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final NavigatorState navigator = Navigator.of(context);
    if (route.isCurrent) {
      navigator.pop(false);
    } else {
      navigator.removeRoute<Object?>(route, false);
    }
  }

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: 360),
    child: SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          widget.builder(context),
          const SizedBox(height: 12),
          Text(
            t.ai_mcp_confirm_expire(minutes: '${widget.timeout.inMinutes}'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    ),
  );
}
