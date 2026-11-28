/// 长任务轮询（spec `docs/specs/2026-10-26-ai-operations-agent-design.md` §6.1）：
/// [FushiOp.longRunning] 操作执行后按结果里的任务 id 读 [FushiOp.taskStatus]，直到
/// 任务结束再通知一次。app 的 AI 工具箱与服务端的 AI 工具箱用的是这同一份。
library;

import 'dart:async';

import '../ctl_routes.dart';
import 'fushi_op.dart';

/// 长任务结束的通知：哪场会话、哪个操作、哪个任务、最后一次状态读数。
typedef OpTaskFinished =
    void Function(
      String sessionId,
      String opId,
      String taskId,
      OpTaskStatus status,
    );

/// 盯长任务直到结束。一个工具箱一个；[dispose] 停掉所有在途的轮询。
class OpTaskWatcher {
  OpTaskWatcher({
    DateTime Function()? clock,
    this.pollInterval = const Duration(seconds: 3),
    this.maxWatch = const Duration(hours: 6),
  }) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  /// 轮询间隔与最长盯多久。
  final Duration pollInterval;
  final Duration maxWatch;

  /// 任务结束时通知（会话据此在对话里报告并自动续一轮）。
  OpTaskFinished? onFinished;

  bool _disposed = false;

  /// 停掉所有在途的轮询。
  void dispose() => _disposed = true;

  /// [op] 这次执行的结果 [result] 对应的任务 id；是 [FushiOp.longRunning] 且结果里
  /// 带任务 id 时在后台开始轮询。没有任务 id 返回 null。
  String? track(String sessionId, FushiOp op, Object? result) {
    final String? taskId = op.taskIdFrom(result);
    final Future<OpTaskStatus> Function(String taskId)? read = op.taskStatus;
    if (op.longRunning && taskId != null && read != null) {
      unawaited(_watch(sessionId, op.id, taskId, read));
    }
    return taskId;
  }

  /// 轮询一个任务直到结束（或超过 [maxWatch] / 已 [dispose]）。状态路由报 404（任务
  /// 记录已没了）当失败结束；其它错误继续轮询。
  Future<void> _watch(
    String sessionId,
    String opId,
    String taskId,
    Future<OpTaskStatus> Function(String taskId) read,
  ) async {
    final DateTime deadline = _clock().add(maxWatch);
    while (!_disposed && _clock().isBefore(deadline)) {
      await Future<void>.delayed(pollInterval);
      if (_disposed) return;
      OpTaskStatus status;
      try {
        status = await read(taskId);
      } on CtlFailure catch (failure) {
        if (failure.status != 404) continue;
        status = OpTaskStatus(
          terminal: true,
          summary: failure.message ?? failure.code,
        );
      } on Object {
        continue;
      }
      // 读状态的这一拍里会话可能已经关了：不再对关掉的会话续轮。
      if (_disposed) return;
      if (!status.terminal) continue;
      onFinished?.call(sessionId, opId, taskId, status);
      return;
    }
  }
}
