#!/usr/bin/env node
// Claude Code PreToolUse hook (Bash / PowerShell): everything that may change a shell command, in one process.
//
// Claude Code runs the hooks of one call side by side, and of several `updatedInput` only one takes effect. As three
// hooks they had to keep out of each other's way: a heavy command that another hook would touch as well was refused
// and had to be sent again, for 150,000 to 360,000 tokens of context each time. Here each step works on what the one
// before it left, and one answer goes out:
//
//   1. static_path.mjs           equivalent spelling that worktree isolation can check (Bash)
//   2. subagent_wait_slice.mjs   a subagent's waiting call is refused, its foreground timeout capped
//   3. require_heavy_lease.mjs   heavy work goes through the scheduler, or is refused
//
// A step that refuses ends it. A new rewrite of shell commands becomes a step here, never a hook of its own. Hooks that
// only refuse may stay apart: a refusal wins over any rewrite.
//
// SUBAGENT_WAIT_FLAG turns step 2 on. Its refusal promises that subagent_hold_stop.mjs (SubagentStop) waits instead, so
// the flag is registered together with that hook only: install_heavy_hooks.mjs --install. Codex has a hook of its own:
// require_heavy_lease.mjs --codex.

import { reviewProjects } from './heavy_projects.mjs';
import { answer as heavyAnswer } from './require_heavy_lease.mjs';
import { staticPathToolInput } from './static_path.mjs';
import { refusesWait, slicedToolInput, WAIT_REFUSED } from './subagent_wait_slice.mjs';

export const SUBAGENT_WAIT_FLAG = '--subagent-wait';

/**
 * The hook's answer to a PreToolUse payload, or null: the call stays as it is.
 * @param {any} payload
 * @param {{ subagentWait?: boolean, env?: Record<string, string | undefined>, inspect?: Function }} [options]
 */
export function answer(payload, { subagentWait = false, env = {}, inspect } = {}) {
  if (payload?.hook_event_name && payload.hook_event_name !== 'PreToolUse') return null;
  if (payload?.tool_name !== 'Bash' && payload?.tool_name !== 'PowerShell') return null;
  if (payload.tool_input === null || typeof payload.tool_input !== 'object') return null;
  let now = payload;
  const take = (/** @type {Record<string, unknown> | null} */ input) => {
    if (input !== null) now = { ...now, tool_input: input };
  };
  take(staticPathToolInput(now, env));
  if (subagentWait) {
    if (refusesWait(now)) {
      return { hookSpecificOutput: {
        hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: WAIT_REFUSED,
      } };
    }
    take(slicedToolInput(now));
  }
  const heavy = heavyAnswer(now, { env, inspect });
  if (heavy !== null) return heavy;
  return now === payload ? null : { hookSpecificOutput: { hookEventName: 'PreToolUse', updatedInput: now.tool_input } };
}

async function main() {
  process.stdin.setEncoding('utf8');
  let raw = '';
  for await (const chunk of process.stdin) raw += chunk;
  let payload;
  try {
    payload = JSON.parse(raw);
  } catch {
    return; // Not ours to judge.
  }
  const out = answer(payload, {
    subagentWait: process.argv.includes(SUBAGENT_WAIT_FLAG), env: process.env, inspect: reviewProjects,
  });
  if (out !== null) process.stdout.write(JSON.stringify(out));
}

// By name: a path spelled another way (a link, `d:/`) must not turn it off without a word.
if (process.argv[1]?.endsWith('command_hook.mjs')) await main();
