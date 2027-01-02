#!/usr/bin/env node
// Claude Code SubagentStop hook: a subagent whose own background command is still running does not end its turn.
//
// Without it, a subagent that starts a build with run_in_background and ends its turn with "waiting for the build" is
// reported to the main conversation ("... is waiting on its own background work"), which wakes it, re-reads its whole
// context and makes it say something. One session of 2026-12-23: 522 such wake-ups against 153 finished agents.
//
// The hook waits here, at no token cost, until one of the agent's own commands ends, then blocks the stop and names the
// output to read. The main conversation hears from the agent when it has really finished (or has only other agents to
// wait for, which this does not hold). Maintenance: ~/.claude/docs/global-rules-notes.md「子代理做完才回报」.
//
// Installed together with command_hook.mjs --subagent-wait, which refuses the polling this replaces:
//   node tool/claude_hooks/install_heavy_hooks.mjs --install

import { closeSync, existsSync, fstatSync, lstatSync, openSync, readFileSync, readSync, statSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';

/**
 * One wait: until the command ends, at most an hour. Then the agent looks once whether the command hangs, and is held
 * again. It used to be 270 s, to keep the 5-minute prompt cache warm: that woke every waiting agent every 4.5 minutes to
 * say one word (1088 times in three days). The owner chose silence (2026-12-25) over the cache it saves: about 4 % more
 * subagent quota, by those three days.
 */
export const HOLD_MS = 60 * 60 * 1000;

/**
 * Claude Code kills a subagent that shows no progress for this long ("Agent stalled", 600 s unless set), and a hook that
 * waits is no progress. --install raises it above [HOLD_MS].
 */
export const STALL_ENV = 'CLAUDE_ASYNC_AGENT_STALL_TIMEOUT_MS';

/** In Claude Code's directory: the settings from before --install changed the limits. */
export const LIMITS_BACKUP = 'settings.json.bak-subagent-wait-slice';

/** The flag --install registers together with a hook timeout above [HOLD_MS]. */
export const FULL_HOLD_FLAG = '--full-hold';

/**
 * How long this process may wait. An agent that was running when --install changed the limits may still have the old hook
 * timeout (330 s) and stall limit (600 s): there it has to hand control back before both, or the agent is cut off.
 * @param {string[]} args
 * @param {Record<string, string | undefined>} env
 * @param {string} transcript The agent's.
 * @param {string} settingsBackup Written by --install each time it changes the settings, so its time is that of the change.
 */
export function holdLimit(args, env, transcript, settingsBackup) {
  const began = Date.parse(/"timestamp":\s*"([^"]+)"/.exec(transcript)?.[1] ?? '');
  const raised = statSync(settingsBackup, { throwIfNoEntry: false })?.mtimeMs ?? 0;
  return args.includes(FULL_HOLD_FLAG) && Number(env[STALL_ENV]) > HOLD_MS && began > raised ? HOLD_MS : 270 * 1000;
}

const POLL_MS = 1000;

/** Where Claude Code keeps its task outputs: `<temp>/claude[-uid]/<project>/<session>/tasks/`. */
function tempDirs() {
  return [process.env.CLAUDE_CODE_TMPDIR, os.tmpdir(), ...(process.platform === 'win32' ? [] : ['/tmp', '/private/tmp'])]
    .filter((dir) => typeof dir === 'string' && dir.length > 0);
}

/**
 * [file] when it is the output file Claude Code gives task [id] on this machine, else null. Decided from the text alone,
 * before anything touches the disk: opening a network path would already hand this user's credentials to its server.
 * @param {string} id
 * @param {string} file
 * @returns {string | null}
 */
export function taskOutput(id, file) {
  if (!/^\w{1,32}$/.test(id) || /^[\\/]{2}/.test(file) || !path.isAbsolute(file) || /[\0-\x1f]/.test(file)) return null;
  const full = path.resolve(file);
  if (/^[\\/]{2}/.test(full)) return null;
  for (const dir of tempDirs()) {
    const inside = path.relative(path.resolve(dir), full).split(path.sep);
    if (inside.length === 5 && /^claude(-\w+)?$/.test(inside[0]) && /^[\w-]+$/.test(inside[1]) &&
      /^[0-9a-f-]{36}$/i.test(inside[2]) && inside[3] === 'tasks' && inside[4] === `${id}.output`) return full;
  }
  return null;
}

const LAUNCH = String.raw`Command (?:running in background with ID: (\w+)|[^\n]*?moved to the background \(ID: (\w+)\)[^\n]*?)\. Output is being written to: ([^\n]+?\.output)\.`;

/**
 * The agent's own background commands, started there or moved there by a timeout: id -> output file.
 *
 * Read from the notice Claude Code puts into the result of the Bash / PowerShell call. A result also carries whatever the
 * command printed, so a notice counts only where that output cannot stand: alone at the start of the result. The one
 * that follows partial output of a command moved to the background counts when Claude Code itself lists its id
 * ([running], from the hook input). Every path is checked by [taskOutput].
 * @param {string} transcript
 * @param {Set<string>} [running] Ids of the running tasks.
 */
export function launched(transcript, running = new Set()) {
  const out = new Map();
  /** @type {Map<string, any>} */
  const shells = new Map();
  for (const line of transcript.split('\n')) {
    if (!line.includes('Output is being written to: ') && !line.includes('"tool_use"')) continue;
    let row;
    try {
      row = JSON.parse(line);
    } catch {
      continue; // the last line may be half written
    }
    const content = row?.message?.content;
    if (!Array.isArray(content)) continue;
    for (const block of content) {
      if (row.type === 'assistant' && block?.type === 'tool_use' && ['Bash', 'PowerShell'].includes(block.name)) {
        shells.set(block.id, block.input);
      }
      if (row.type !== 'user' || block?.type !== 'tool_result' || !shells.has(block.tool_use_id)) continue;
      const text = typeof block.content === 'string'
        ? block.content
        : (block.content ?? []).map((part) => part?.text ?? '').join('\n');
      const first = new RegExp(`^${LAUNCH}`).exec(text);
      // "running in background" is only ever said to a call that asked for it.
      const asked = first !== null && (first[1] === undefined || shells.get(block.tool_use_id)?.run_in_background === true);
      const found = asked ? first : [...text.matchAll(new RegExp(`^${LAUNCH}`, 'gm'))].filter((m) => running.has(m[1] ?? m[2])).at(-1);
      if (!found) continue;
      const id = found[1] ?? found[2];
      const file = taskOutput(id, found[3]);
      if (file !== null) out.set(id, file);
    }
  }
  return out;
}

/** How the command ended by its output file's last line, or null while it runs. */
export function ending(file) {
  let fd;
  try {
    if (!lstatSync(file).isFile()) return null; // a link could lead anywhere
    fd = openSync(file, 'r');
  } catch {
    return null;
  }
  try {
    const size = fstatSync(fd).size;
    const tail = Buffer.alloc(Math.min(size, 200));
    readSync(fd, tail, 0, tail.length, size - tail.length);
    return /\[(exited with code -?\d+|killed)\]\s*$/.exec(tail.toString('utf8'))?.[1] ?? null;
  } finally {
    closeSync(fd);
  }
}

/**
 * The agent's own commands that ended without it hearing of it: nothing after the launch names them. A command that is
 * over before the agent has finished saying "waiting for it" is in no list of running tasks any more.
 */
export function unheard(transcript, files, running) {
  const out = [];
  for (const [id, file] of files) {
    if (running.has(id) || ending(file) === null) continue;
    const launch = transcript.indexOf(`ID: ${id}`);
    const next = transcript.indexOf('\n', launch);
    if (next === -1 || !transcript.includes(id, next)) out.push(id);
  }
  return out;
}

/**
 * Whether the agent has handed in its structured result (a workflow agent with a schema). That ends it whatever a stop
 * hook answers, so waiting here would only hold the workflow up (three agents of 2026-12-24/25: 150 to 270 s each).
 */
export function handedIn(transcript) {
  for (const line of transcript.trimEnd().split('\n').reverse()) {
    if (!line.includes('"type":"assistant"') && !line.includes('"type": "assistant"')) continue;
    try {
      const row = JSON.parse(line);
      if (row.type === 'assistant') return (row.message?.content ?? []).some((b) => b?.type === 'tool_use' && b.name === 'StructuredOutput');
    } catch {
      continue; // half written
    }
  }
  return false;
}

/** The time of the last thing the agent was told: whatever was sent to it later, it has not seen. */
function lastHeard(transcript) {
  for (const line of transcript.trimEnd().split('\n').reverse()) {
    if (!line.includes('"user"')) continue;
    try {
      const row = JSON.parse(line);
      if (row.type === 'user' && row.timestamp) return Date.parse(row.timestamp);
    } catch {
      continue; // half written
    }
  }
  return Date.now();
}

/** The agent id in the result [row] of an Agent call: Claude Code's own field, else its notice, which ends the text. */
function launchedAgent(row, block) {
  const own = row.toolUseResult?.agentId ?? row.toolUseResult?.agent_id;
  if (typeof own === 'string') return own;
  const text = typeof block.content === 'string'
    ? block.content
    : (block.content ?? []).map((part) => part?.text ?? '').join('\n');
  return [...text.matchAll(/^agent(?:Id|_id): (\S+)/gm)].at(-1)?.[1] ?? null;
}

const CHUNK = 4 * 1024 * 1024;

/**
 * Tells whether the main conversation has sent agent [id] a message after [since]. Such a message reaches the agent only
 * when it goes on, so a long wait would sit on it. Each call reads what was added to the main transcript [file].
 *
 * A named agent is addressed by its name, which only its launch ties to the id: the first call therefore reads the whole
 * transcript. A name belongs to the agent launched with it last, as SendMessage itself has it.
 * @param {string | undefined} file
 * @param {string} id
 * @param {number} since
 * @returns {() => boolean}
 */
export function messageWatch(file, id, since) {
  let at = 0;
  let rest = Buffer.alloc(0);
  /** @type {Map<string, string>} Agent calls without a result yet: tool use id -> name. */
  const launching = new Map();
  /** @type {Map<string, string>} name -> agent id. */
  const named = new Map();

  /** Takes in one line; true when it sends the agent a new message. */
  const sends = (/** @type {string} */ line) => {
    const calls = line.includes('"SendMessage"') || line.includes('"Agent"') || line.includes('"Task"');
    if (!calls && !(launching.size > 0 && line.includes('"tool_result"'))) return false;
    let row;
    try {
      row = JSON.parse(line);
    } catch {
      return false;
    }
    const content = row?.message?.content;
    if (!Array.isArray(content)) return false;
    let sent = false;
    for (const block of content) {
      if (row.type === 'user' && block?.type === 'tool_result' && launching.has(block.tool_use_id)) {
        const agent = launchedAgent(row, block);
        if (agent !== null) named.set(launching.get(block.tool_use_id), agent);
        launching.delete(block.tool_use_id);
      }
      if (row.type !== 'assistant' || block?.type !== 'tool_use') continue;
      if (['Agent', 'Task'].includes(block.name) && typeof block.input?.name === 'string') {
        launching.set(block.id, block.input.name);
      }
      if (block.name !== 'SendMessage' || typeof block.input?.to !== 'string' || !(Date.parse(row.timestamp) > since)) continue;
      const to = block.input.to.replace(/ \[[^\]]*\]$/, ''); // a listing shows, and SendMessage takes, "name [ref]"
      if (to === id || named.get(to) === id) sent = true;
    }
    return sent;
  };

  return () => {
    let fd;
    try {
      fd = openSync(file ?? '', 'r');
    } catch {
      return false;
    }
    try {
      const size = fstatSync(fd).size;
      let sent = false;
      while (at < size) {
        const added = Buffer.alloc(Math.min(size - at, CHUNK));
        const got = readSync(fd, added, 0, added.length, at);
        if (got === 0) break;
        at += got;
        const lines = Buffer.concat([rest, added.subarray(0, got)]);
        const end = lines.lastIndexOf(10) + 1;
        rest = lines.subarray(end);
        // Every line is taken in, also after a hit: later ones may carry launches.
        for (const line of lines.subarray(0, end).toString('utf8').split('\n')) sent = sends(line) || sent;
      }
      return sent;
    } finally {
      closeSync(fd);
    }
  };
}

/** What to answer: null lets the agent stop, a string keeps it going. */
export async function hold(payload, { holdMs = HOLD_MS, pollMs = POLL_MS } = {}) {
  if (typeof payload?.agent_id !== 'string' || !Array.isArray(payload.background_tasks)) return null;
  const running = payload.background_tasks.filter((t) => t?.type === 'shell' && t.status === 'running');
  if (!existsSync(payload.agent_transcript_path ?? '')) return null;
  const transcript = readFileSync(payload.agent_transcript_path, 'utf8');
  if (handedIn(transcript)) return null;
  const files = launched(transcript, new Set(running.map((t) => t.id)));
  const told = (/** @type {string[]} */ ids) => {
    const list = ids.map((id) => `${id}（${ending(files.get(id))}，输出在 ${files.get(id)}）`).join('；');
    return `你的后台命令已结束：${list}。读需要的输出，接着把任务做完；全部做完或确实受阻时才写最终回报。` +
      '还要等别的后台命令时，直接结束本轮即可，会替你等到它结束，不用轮询。';
  };
  const missed = unheard(transcript, files, new Set(running.map((t) => t.id)));
  if (missed.length > 0) return told(missed);
  // background_tasks is the whole session's: other agents' and the main conversation's commands are not ours to wait for.
  const own = running.filter((t) => files.has(t.id) && existsSync(files.get(t.id)));
  if (own.length === 0) return null;

  const ids = own.map((t) => t.id).join('、');
  const messaged = messageWatch(payload.transcript_path, payload.agent_id, lastHeard(transcript));
  const until = Date.now() + holdMs;
  for (;;) {
    const done = own.map((t) => t.id).filter((id) => ending(files.get(id)) !== null);
    if (done.length > 0) return told(done);
    if (messaged()) {
      // Claude Code hands a queued message over after a tool call, not when a stop is blocked.
      return '主会话给你发了新消息，正文要等你调用一次工具后才送到：先用 Bash 跑一次 `date`，再按消息办。' +
        `后台命令 ${ids} 仍在运行，办完直接结束本轮，会继续替你等。`;
    }
    if (Date.now() >= until) {
      return holdMs < HOLD_MS
        ? `后台命令 ${ids} 仍在运行，会继续替你等：只回「续等」两个字结束本轮，不调用工具、不写进度。`
        : `后台命令 ${ids} 已等满 1 小时仍在运行：看一次它的输出和进程，判断是否卡死。` +
          '还在推进就直接结束本轮，会继续替你等；卡死就停掉它，查明原因再处理。';
    }
    await sleep(pollMs);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  let raw = '';
  for await (const chunk of process.stdin) raw += chunk;
  let reason = null;
  try {
    const payload = JSON.parse(raw);
    const transcript = existsSync(payload.agent_transcript_path ?? '') ? readFileSync(payload.agent_transcript_path, 'utf8') : '';
    const backup = path.join(process.env.CLAUDE_CONFIG_DIR || path.join(os.homedir(), '.claude'), LIMITS_BACKUP);
    reason = await hold(payload, { holdMs: holdLimit(process.argv, process.env, transcript, backup) });
  } catch (error) {
    process.stderr.write(`subagent_hold_stop: ${error?.message}\n`); // never keep an agent from stopping over our own fault
  }
  if (reason !== null) process.stdout.write(JSON.stringify({ decision: 'block', reason }));
}
