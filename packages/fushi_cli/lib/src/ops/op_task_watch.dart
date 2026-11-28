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

/// 盯长任务直到结束。一个工具箱一个；[release] 停掉一场会话的轮询，[dispose] 停掉
/// 全部。
///
/// 同一场会话的同一个任务同一时刻只有一条轮询：[track]（刚执行完）与 [rewatch]
/// （会话从存档读回）撞上已在盯的任务时什么都不做。
class OpTaskWatcher {
  OpTaskWatcher({
    required FushiOp? Function(String opId) opOf,
    DateTime Function()? clock,
    this.pollInterval = defaultPollInterval,
    this.maxWatch = const Duration(hours: 6),
  }) : _opOf = opOf,
       _clock = clock ?? DateTime.now;

  static const Duration defaultPollInterval = Duration(seconds: 3);

  /// 按操作 id 查目录（[rewatch] 只有存档里的操作 id，状态读数要从目录取）。
  final FushiOp? Function(String opId) _opOf;
  final DateTime Function() _clock;

  /// 轮询间隔与最长盯多久。
  final Duration pollInterval;
  final Duration maxWatch;

  /// 任务结束时通知（会话据此在对话里报告并自动续一轮）。
  OpTaskFinished? onFinished;

  /// 在途的轮询：(会话 id, 任务 id) → 这条轮询的令牌。令牌被换掉 / 拿掉的轮询在
  /// 下一拍自己退出，不再读状态、不再通知。
  final Map<(String, String), Object> _watches = <(String, String), Object>{};

  bool _disposed = false;

  /// 此刻在盯的任务数（测试 / 诊断用）。
  int get watchCount => _watches.length;

  /// 停掉所有在途的轮询。
  void dispose() {
    _disposed = true;
    _watches.clear();
  }

  /// 停掉 [sessionId] 这场会话的轮询（会话离开内存：切走 / 关闭）。它存档里仍是
  /// running 的任务，下次读回时由 [rewatch] 接着盯。
  void release(String sessionId) => _watches.removeWhere(
    ((String, String) key, Object _) => key.$1 == sessionId,
  );

  /// [op] 这次执行的结果 [result] 对应的任务 id；是 [FushiOp.longRunning] 且结果里
  /// 带任务 id 时在后台开始轮询。没有任务 id 返回 null。
  String? track(String sessionId, FushiOp op, Object? result) {
    final String? taskId = op.taskIdFrom(result);
    if (op.longRunning && taskId != null) {
      _start(sessionId, op.id, taskId, op.taskStatus, readFirst: false);
    }
    return taskId;
  }

  /// 重新盯一个存档里仍是 running 的任务（会话从存档读回内存时）：立刻读一次状态
  /// ——存档之后任务多半已经结束，或任务记录已经没了（进程重启后任务表清空，状态
  /// 路由 404）——还没结束再按 [pollInterval] 轮询。操作已不在目录里（读不到状态）
  /// 的按失败结束：没人能再给这条任务一个终态。
  void rewatch(String sessionId, String opId, String taskId) {
    final FushiOp? op = _opOf(opId);
    _start(
      sessionId,
      opId,
      taskId,
      op != null && op.longRunning ? op.taskStatus : null,
      readFirst: true,
    );
  }

  void _start(
    String sessionId,
    String opId,
    String taskId,
    Future<OpTaskStatus> Function(String taskId)? read, {
    required bool readFirst,
  }) {
    if (_disposed) return;
    final (String, String) key = (sessionId, taskId);
    if (_watches.containsKey(key)) return;
    final Object token = Object();
    _watches[key] = token;
    unawaited(_watch(key, token, opId, read, readFirst: readFirst));
  }

  /// 轮询一个任务直到结束（或超过 [maxWatch] / 已 [release] / 已 [dispose]）。状态
  /// 路由报 404（任务记录已没了）当失败结束；其它错误继续轮询。
  Future<void> _watch(
    (String, String) key,
    Object token,
    String opId,
    Future<OpTaskStatus> Function(String taskId)? read, {
    required bool readFirst,
  }) async {
    bool live() => !_disposed && identical(_watches[key], token);
    final (String sessionId, String taskId) = key;
    try {
      if (read == null) {
        // 通知一律异步发出：调用方（会话刚读回）此刻还没装配完。
        await Future<void>.value();
        if (!live()) return;
        _watches.remove(key);
        onFinished?.call(
          sessionId,
          opId,
          taskId,
          OpTaskStatus(
            terminal: true,
            summary: 'operation $opId can no longer report task $taskId',
          ),
        );
        return;
      }
      final DateTime deadline = _clock().add(maxWatch);
      bool wait = !readFirst;
      while (live() && _clock().isBefore(deadline)) {
        if (wait) {
          await Future<void>.delayed(pollInterval);
          if (!live()) return;
        }
        wait = true;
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
        if (!live()) return;
        if (!status.terminal) continue;
        _watches.remove(key);
        onFinished?.call(sessionId, opId, taskId, status);
        return;
      }
    } finally {
      if (identical(_watches[key], token)) _watches.remove(key);
    }
  }
}
