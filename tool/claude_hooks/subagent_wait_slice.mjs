// A step of command_hook.mjs (Bash / PowerShell): inside a subagent, cap a
// foreground command's `timeout` below the 5-minute prompt-cache TTL.
//
// Subagent requests are cached for 5 minutes (the main conversation gets one
// hour). A foreground command that blocks longer makes the next request
// rewrite the subagent's whole context. 2026-11-20 audit of this machine's
// transcripts: 1752 such misses in 10 days, 197M tokens rewritten, 98% right
// after one blocking shell call, median gap 10.1 min = the 600000 ms ceiling.
//
// At its timeout a foreground command is moved to the background, not killed,
// so the cap only hands control back while the cache is still warm. Calls
// from the main conversation, background calls and calls without an explicit
// timeout (default 120 s) are left alone.
//
// A foreground call of a subagent that only sits and waits (a `sleep` in an
// until / while / for loop, or a long `sleep`; foreground_wait.mjs) is
// refused: the subagent ends its turn instead, and subagent_hold_stop.mjs
// (SubagentStop) waits for its background commands at no token cost and hands
// it the result. install_heavy_hooks.mjs --install sets both up, so one never
// comes without the other.
//
// A run in the scheduler's queue is never given up: the subagent waits at no
// token cost, and a job that leaves the queue takes its demand with it, so no
// cloud machine is asked for (BUG-6994).

import { foregroundWait } from './foreground_wait.mjs';

/** Why a waiting call is refused, and what to do instead. */
export const WAIT_REFUSED =
  '子代理不在前台等待：这条命令没有执行，它会空等并多耗一轮。' +
  '等自己放到后台（或超时转后台）的命令：直接结束本轮，不调用工具，它一结束就会把退出码和输出路径交给你接着做。' +
  '等 CI、远端、别的进程：把「条件成立才退出」的循环用 run_in_background: true 起一次（不套 timeout），再结束本轮。' +
  '这条命令里等待以外的部分照常单独发；还有别的事可做就先做完。';

/** 4.5 minutes: margin under the 5-minute TTL for the request round trip. */
export const SUBAGENT_FOREGROUND_TIMEOUT_MS = 270000;

/**
 * The tool input to run instead, or null when the call is left as it is.
 * @param {unknown} payload PreToolUse hook input.
 * @returns {Record<string, unknown> | null}
 */
export function slicedToolInput(payload) {
  if (payload === null || typeof payload !== 'object') return null;
  // `agent_id` is only present when the hook fires inside a subagent;
  // `agent_type` alone also appears in a `claude --agent` main session.
  if (typeof payload.agent_id !== 'string' || payload.agent_id.length === 0) return null;
  if (payload.tool_name !== 'Bash' && payload.tool_name !== 'PowerShell') return null;
  const input = payload.tool_input;
  if (input === null || typeof input !== 'object') return null;
  // updatedInput replaces the whole tool input, so every other field rides along.
  const out = { ...input };
  let changed = false;
  if (
    input.run_in_background !== true &&
    typeof input.timeout === 'number' &&
    input.timeout > SUBAGENT_FOREGROUND_TIMEOUT_MS
  ) {
    out.timeout = SUBAGENT_FOREGROUND_TIMEOUT_MS;
    changed = true;
  }
  return changed ? out : null;
}

/**
 * Whether [payload] is a subagent's foreground call that only sits and waits.
 * @param {any} payload PreToolUse hook input.
 * @returns {boolean}
 */
export function refusesWait(payload) {
  if (typeof payload?.agent_id !== 'string' || payload.agent_id.length === 0) return false;
  if (payload.tool_name !== 'Bash' && payload.tool_name !== 'PowerShell') return false;
  return foregroundWait(payload.tool_name, payload.tool_input ?? {}) !== null;
}

// It used to install itself. Silence would look like success.
if (process.argv[1]?.endsWith('subagent_wait_slice.mjs') && process.argv.includes('--install')) {
  console.error('moved: node tool/claude_hooks/install_heavy_hooks.mjs --install');
  process.exitCode = 64;
}
