/// 操作目录的长任务结束 → agent 会话（spec
/// `docs/specs/2026-10-26-ai-operations-agent-design.md` §6.1）。app 本机 AI 页、app 当
/// 互联 host、服务端当 host 三处用的是这同一份。
library;

import 'package:fushi_cli/fushi_cli.dart' show OpTaskStatus, OpTaskWatcher;

import 'package:fushi_engine/ai/agent/agent_session.dart';

/// 会话进内存时（新开 / 从存档续接都走这里）重新盯它仍是 running 的长任务。
///
/// 存档里的 running 只是存档那一刻的读数：任务可能在没人盯的时候结束了，也可能
/// 随进程重启一起没了（任务表在进程内）。[tasks] 立刻读一次状态，结束 / 已不存在
/// 的经 [OpTaskWatcher.onFinished] 走与正常结束相同的路径（条目进终态、续一轮、
/// 存档）；已在盯的任务不会盯第二遍。
void rewatchAgentSessionOpTasks(AgentSession session, OpTaskWatcher tasks) {
  for (final ({String opId, String taskId}) task in session.runningTasks) {
    tasks.rewatch(session.id, task.opId, task.taskId);
  }
}

/// 把一次长任务的最终状态（[OpTaskWatcher] 的通知）交给 [session]：条目标成
/// done / failed、在对话里插一条通知、自动续一轮（[AgentSession.continueAfterTask]）。
Future<void> continueAgentSessionAfterOpTask(
  AgentSession session, {
  required String opId,
  required String taskId,
  required OpTaskStatus status,
}) => session.continueAfterTask(
  taskId,
  opId: opId,
  succeeded: status.succeeded,
  status: <String, Object?>{
    if (status.summary != null) 'summary': status.summary,
    if (status.data != null) 'data': status.data,
  },
  summary: status.summary,
);
