/// 长任务轮询（spec `docs/specs/2026-10-26-ai-operations-agent-design.md` §6.1）：
/// [FushiOp.longRunning] 操作执行后按结果里的任务 id 读 [FushiOp.taskStatus]，直到
/// 任务结束再通知一次。app 的 AI 工具箱与服务端的 AI 工具箱用的是这同一份。
library;

import 'dart:async';

import 'package:fushi_cli/src/ctl_routes.dart';
import 'package:fushi_cli/src/ops/fushi_op.dart';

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
/// 任务的身份是（会话 id, 操作 id, 任务 id）：任务 id 只在起它的那个操作背后的
/// 登记表里唯一（同一本书的标注与生成各有一个任务，两条都要盯）。同一个任务同一
/// 时刻只有一条轮询：[track]（刚执行完）与 [rewatch]（会话从存档读回）撞上已在盯
/// 的任务时什么都不做。
///
/// 开始盯的任务一定会得到一次 [onFinished]（除非会话先 [release] / 整个 [dispose]）：
/// 任务结束、任务记录没了（404）、操作已不在目录里、盯满 [maxWatch] 还没结束，都按
/// 终态通知——条目不会停在「进行中」却没人盯。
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

  /// 在途的轮询：(会话 id, 操作 id, 任务 id) → 这条轮询的令牌。令牌被换掉 / 拿掉
  /// 的轮询在下一拍自己退出，不再读状态、不再通知。
  final Map<_WatchKey, Object> _watches = <_WatchKey, Object>{};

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
    (_WatchKey key, Object _) => key.sessionId == sessionId,
  );

  /// [op] 这次执行的结果 [result] 对应的任务 id；是 [FushiOp.longRunning] 且结果里
  /// 带任务 id 时在后台开始轮询。没有任务 id 返回 null。
  ///
  /// 工具箱执行完任何操作（不分风险等级）都从这里取任务 id：会话把「长任务 + 有
  /// 任务 id」的条目标成进行中，这里按同一个条件开始盯，两边不会对不上。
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
    final _WatchKey key = (sessionId: sessionId, opId: opId, taskId: taskId);
    if (_watches.containsKey(key)) return;
    final Object token = Object();
    _watches[key] = token;
    unawaited(_watch(key, token, read, readFirst: readFirst));
  }

  /// 轮询一个任务直到拿到终态，然后通知一次。已 [release] / 已 [dispose] 的轮询
  /// 直接退出、不通知。
  Future<void> _watch(
    _WatchKey key,
    Object token,
    Future<OpTaskStatus> Function(String taskId)? read, {
    required bool readFirst,
  }) async {
    bool live() => !_disposed && identical(_watches[key], token);
    final OpTaskStatus? status;
    if (read == null) {
      // 通知一律异步发出：调用方（会话刚读回）此刻还没装配完。
      await Future<void>.value();
      status = OpTaskStatus(
        terminal: true,
        summary:
            'operation ${key.opId} can no longer report task ${key.taskId}',
      );
    } else {
      status = await _poll(key.taskId, read, live, readFirst: readFirst);
    }
    if (status == null || !live()) return;
    _watches.remove(key);
    onFinished?.call(key.sessionId, key.opId, key.taskId, status);
  }

  /// 读状态直到终态。状态路由报 404（任务记录已没了）当失败结束；其它错误继续
  /// 轮询；盯满 [maxWatch] 还没结束按超时结束（带上最后一次读数）。[live] 变假
  /// （会话已关）返回 null。
  Future<OpTaskStatus?> _poll(
    String taskId,
    Future<OpTaskStatus> Function(String taskId) read,
    bool Function() live, {
    required bool readFirst,
  }) async {
    final DateTime deadline = _clock().add(maxWatch);
    OpTaskStatus? last;
    bool wait = !readFirst;
    while (live() && _clock().isBefore(deadline)) {
      if (wait) await Future<void>.delayed(pollInterval);
      wait = true;
      if (!live()) return null;
      try {
        last = await read(taskId);
      } on CtlFailure catch (failure) {
        if (failure.status != 404) continue;
        return OpTaskStatus(
          terminal: true,
          summary: failure.message ?? failure.code,
        );
      } on Object {
        continue;
      }
      if (last.terminal) return last;
    }
    if (!live()) return null;
    final String waited = maxWatch.inMinutes >= 1
        ? '${maxWatch.inMinutes} min'
        : '${maxWatch.inSeconds} s';
    return OpTaskStatus(
      terminal: true,
      summary:
          'task $taskId was still running after $waited; stopped watching it'
          '${last?.summary == null ? '' : ' (last status: ${last!.summary})'}',
      data: last?.data,
    );
  }
}

typedef _WatchKey = ({String sessionId, String opId, String taskId});
