import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiSnackBar;
import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart'
    show HostSubscriptionRejected;

/// 任务 / 订阅动作要动下载器，而此刻没有下载管线（后端没配好，或运行时没起来）。
class DownloadPipelineUnavailable implements Exception {
  const DownloadPipelineUnavailable();

  /// 逐条失败清单直接显示 `'$error'`，这里就给本地化文案。
  @override
  String toString() => t.download_backend_not_configured;
}

/// 用户点了要动下载器的动作时取管线；没有就抛 [DownloadPipelineUnavailable]，由
/// [runDownloadAction] / 批量报告告诉用户，不静默当成做完了。
T requireDownloadPipeline<T extends Object>(T? pipeline) =>
    pipeline ?? (throw const DownloadPipelineUnavailable());

/// 下载 / 订阅动作失败给用户看的一句话。
String downloadActionFailureMessage(Object error) => switch (error) {
  DownloadPipelineUnavailable() ||
  HostSubscriptionRejected(
    reason: 'unsupported',
  ) => t.download_backend_not_configured,
  HostSubscriptionRejected(reason: 'disabled') =>
    t.download_subscription_disabled_enable_first,
  HostSubscriptionRejected(:final String message) => message,
  _ => t.download_task_action_failed(error: '$error'),
};

/// 跑一次用户点的单条下载 / 订阅动作，失败用提示条说清楚。任务页与订阅页共用；批量
/// 动作有自己的聚合报告，不走这里。
Future<void> runDownloadAction(
  BuildContext context,
  Future<void> Function() action,
) async {
  try {
    await action();
  } on Object catch (error) {
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      FushiSnackBar(content: Text(downloadActionFailureMessage(error))),
    );
  }
}
