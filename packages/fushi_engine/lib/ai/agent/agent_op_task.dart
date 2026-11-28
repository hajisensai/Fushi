/// 操作目录的长任务结束 → agent 会话（spec
/// `docs/specs/2026-10-26-ai-operations-agent-design.md` §6.1）。app 本机 AI 页、app 当
/// 互联 host、服务端当 host 三处用的是这同一份。
library;

import 'package:fushi_cli/fushi_cli.dart' show OpTaskStatus;

import 'package:fushi_engine/ai/agent/agent_session.dart';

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
