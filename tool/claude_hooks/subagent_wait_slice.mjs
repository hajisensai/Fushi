#!/usr/bin/env node
// Claude Code PreToolUse hook (Bash / PowerShell): inside a subagent, cap a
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
// it the result. --install sets both up, so one never comes without the other.
//
// It also gives a subagent's `tool/heavy.dart` run a wait limit
// (`--wait-max-min=10`, unless it set one): a queue that already says the
// run will not get a slot within that leaves at once with exit 75 and a
// `gives up now` line (the scheduler's ETA, fushi/tool/sched/sched_policy.dart schedEta) -- the subagent
// reports it not run and its delegator runs it with the batch -- instead of
// the subagent waiting out a queue it cannot outlast (owner, 2026-11-22).
//
// These files use Node built-ins only; this one installs itself and the files
// it needs (INSTALLED_FILES) for the current user, on any machine and for
// every project:
//
//   node subagent_wait_slice.mjs --install
//
// which copies them to ~/.claude/hooks/ and adds a `Bash|PowerShell` PreToolUse
// and a SubagentStop entry to ~/.claude/settings.json (idempotent, old file kept as a backup).

import { copyFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { foregroundWait } from './foreground_wait.mjs';
import { heavyRunIn, segmentSpans } from './shell_segments.mjs';
import { FULL_HOLD_FLAG, HOLD_MS, STALL_ENV } from './subagent_hold_stop.mjs';

const HOOK_FILE = 'subagent_wait_slice.mjs';

const HOLD_FILE = 'subagent_hold_stop.mjs';

/** What --install copies: this hook, the modules it imports and the hook that does the waiting. */
export const INSTALLED_FILES = [HOOK_FILE, 'foreground_wait.mjs', 'shell_segments.mjs', HOLD_FILE];

/** What --install registers. The hold's timeout (s) is above its longest wait. */
const REGISTERED = [
  { event: 'PreToolUse', file: HOOK_FILE, matcher: 'Bash|PowerShell', timeout: 10 },
  { event: 'SubagentStop', file: HOLD_FILE, args: ` ${FULL_HOLD_FLAG}`, timeout: HOLD_MS / 1000 + 60 },
];

/**
 * The least each limit of Claude Code has to be: how often in a row a stop hook may answer "keep going" (default 8), and
 * how long a subagent may show no progress (default 600 s), which has to outlast the hold and its hook timeout.
 */
const LIMITS = { CLAUDE_CODE_STOP_HOOK_BLOCK_CAP: 1000, [STALL_ENV]: HOLD_MS + 5 * 60 * 1000 };

/** Why a waiting call is refused, and what to do instead. */
export const WAIT_REFUSED =
  '子代理不在前台等待：这条命令没有执行，它会空等并多耗一轮。' +
  '等自己放到后台（或超时转后台）的命令：直接结束本轮，不调用工具，它一结束就会把退出码和输出路径交给你接着做。' +
  '等 CI、远端、别的进程：把「条件成立才退出」的循环用 run_in_background: true 起一次（不套 timeout），再结束本轮。' +
  '这条命令里等待以外的部分照常单独发；还有别的事可做就先做完。';

/** 4.5 minutes: margin under the 5-minute TTL for the request round trip. */
export const SUBAGENT_FOREGROUND_TIMEOUT_MS = 270000;

/** A subagent's heavy.dart wait limit, in minutes. */
export const SUBAGENT_HEAVY_WAIT_MAX_MIN = 10;

/** heavy.dart's report flags: no queue, so no wait limit to give. */
const HEAVY_REPORT_FLAGS = /^--(?:status|stats|replay)(?:=|$)/;

/**
 * [command] with every `heavy.dart` run given the subagent wait limit, or
 * null when it has none to give (no such run, every run already sets its
 * own limit, or a `--status` / `--stats` / `--replay` report). A run is a
 * command segment whose command word is `dart` and whose first argument is
 * `.../heavy.dart` (shell_segments.mjs heavyRunIn, the same parse
 * require_heavy_lease.mjs uses); a mention such as `wc -l a.dart heavy.dart`,
 * `grep -n heavy.dart x` or a heredoc body is not one, and the inserted flag
 * would break it. Each run is judged by its own flags, so a limit set on one
 * run of a chained command does not exempt the others (HBK-AUDIT-234).
 * @param {string} command
 * @returns {string | null}
 */
export function withHeavyWaitLimit(command) {
  /** @type {number[]} */
  const insertAt = [];
  for (const segment of segmentSpans(command)) {
    const run = heavyRunIn(segment.text);
    if (run === null) continue;
    if (run.ownArgs.some((a) => a.startsWith('--wait-max-min') || HEAVY_REPORT_FLAGS.test(a))) continue;
    insertAt.push(segment.start + run.script.end);
  }
  if (insertAt.length === 0) return null;
  let out = command;
  for (const at of insertAt.reverse()) {
    out = `${out.slice(0, at)} --wait-max-min=${SUBAGENT_HEAVY_WAIT_MAX_MIN}${out.slice(at)}`;
  }
  return out;
}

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
  if (typeof input.command === 'string') {
    const limited = withHeavyWaitLimit(input.command);
    if (limited !== null) {
      out.command = limited;
      changed = true;
    }
  }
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

async function main() {
  let raw = '';
  for await (const chunk of process.stdin) raw += chunk;
  let payload;
  try {
    payload = JSON.parse(raw);
  } catch {
    return; // Not ours to judge.
  }
  /** @type {Record<string, unknown>} */
  const answer = {};
  if (refusesWait(payload)) {
    answer.permissionDecision = 'deny';
    answer.permissionDecisionReason = WAIT_REFUSED;
  } else {
    const updatedInput = slicedToolInput(payload);
    if (updatedInput !== null) answer.updatedInput = updatedInput;
  }
  if (Object.keys(answer).length === 0) return;
  process.stdout.write(JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', ...answer } }));
}

/**
 * Copy [INSTALLED_FILES] to `<home>/.claude/hooks/` and register the hooks ([REGISTERED]) for the user
 * in `<home>/.claude/settings.json`, bringing older entries up to date. Idempotent; the previous
 * settings file is kept as a `.bak-subagent-wait-slice` copy.
 * @param {string} homeDir The user's home directory.
 * @returns {string[]} What was done, one line each.
 */
export function install(homeDir) {
  const self = fileURLToPath(import.meta.url);
  const claudeDir = path.join(homeDir, '.claude');
  const target = path.join(claudeDir, 'hooks', HOOK_FILE);
  const settingsPath = path.join(claudeDir, 'settings.json');
  const done = [];

  mkdirSync(path.dirname(target), { recursive: true });
  if (path.resolve(self) !== path.resolve(target)) {
    for (const name of INSTALLED_FILES) {
      const to = path.join(path.dirname(target), name);
      copyFileSync(path.join(path.dirname(self), name), to);
      done.push(`copied ${name} -> ${to}`);
    }
  }

  const raw = existsSync(settingsPath) ? readFileSync(settingsPath, 'utf8') : '{}';
  const settings = JSON.parse(raw.replace(/^﻿/, ''));
  settings.hooks ??= {};
  const added = [];
  for (const { event, file, matcher, args = '', timeout } of REGISTERED) {
    const entries = (settings.hooks[event] ??= []);
    const command = `node "${path.join(path.dirname(target), file).replace(/\\/g, '/')}"${args}`;
    const old = entries.flatMap((entry) => entry?.hooks ?? []).find((hook) => String(hook?.command ?? '').includes(file));
    if (old) {
      if (old.command === command && old.timeout === timeout) continue;
      Object.assign(old, { command, timeout });
      added.push(`updated: ${command}`);
      continue;
    }
    entries.push({ ...(matcher ? { matcher } : {}), hooks: [{ type: 'command', command, timeout }] });
    added.push(`registered: ${command}`);
  }
  for (const [name, least] of Object.entries(LIMITS)) {
    if (Number(settings.env?.[name]) >= least) continue;
    settings.env = { ...settings.env, [name]: String(least) };
    added.push(`env: ${name}=${least}`);
  }
  if (added.length === 0) {
    done.push('already registered in settings.json');
    return done;
  }
  if (existsSync(settingsPath)) {
    const backup = `${settingsPath}.bak-subagent-wait-slice`;
    writeFileSync(backup, raw);
    done.push(`backup: ${backup}`);
  }
  writeFileSync(settingsPath, `${JSON.stringify(settings, null, 2)}\n`);
  done.push(...added);
  done.push('new sessions pick it up; running sessions keep their old hook list');
  return done;
}

if (process.argv[1]?.endsWith(HOOK_FILE)) {
  if (process.argv.includes('--install')) {
    console.log(install(os.homedir()).join('\n'));
  } else {
    await main();
  }
}
