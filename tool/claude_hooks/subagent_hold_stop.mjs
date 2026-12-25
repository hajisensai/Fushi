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
// Installed together with subagent_wait_slice.mjs, which refuses the polling this replaces:
//   node tool/claude_hooks/subagent_wait_slice.mjs --install

import { closeSync, existsSync, fstatSync, openSync, readFileSync, readSync } from 'node:fs';
import { setTimeout as sleep } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';

/**
 * One wait. Claude Code kills a subagent that shows no progress for 600 s ("Agent stalled"), and a hook that waits is no
 * progress; a subagent's prompt cache lives 5 minutes. So hand control back before both: the agent answers with one word
 * and is held again.
 */
export const HOLD_MS = 270 * 1000;
const POLL_MS = 1000;

/** The agent's own background commands, started there or moved there by a timeout: id -> output file. */
export function launched(transcript) {
  const out = new Map();
  for (const line of transcript.split('\n')) {
    if (!line.includes('Output is being written to: ')) continue;
    let row;
    try {
      row = JSON.parse(line);
    } catch {
      continue; // the last line may be half written
    }
    const content = row?.message?.content;
    if (row?.type !== 'user' || !Array.isArray(content)) continue;
    for (const block of content) {
      if (block?.type !== 'tool_result') continue;
      const text = typeof block.content === 'string'
        ? block.content
        : (block.content ?? []).map((part) => part?.text ?? '').join('\n');
      const found = /^Command .*\bID: (\w+)\b.*?\. Output is being written to: (.+?\.output)\./m.exec(text);
      if (found) out.set(found[1], found[2]);
    }
  }
  return out;
}

/** How the command ended by its output file's last line, or null while it runs. */
export function ending(file) {
  let fd;
  try {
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

/** What to answer: null lets the agent stop, a string keeps it going. */
export async function hold(payload, { holdMs = HOLD_MS, pollMs = POLL_MS } = {}) {
  if (typeof payload?.agent_id !== 'string' || !Array.isArray(payload.background_tasks)) return null;
  const running = payload.background_tasks.filter((t) => t?.type === 'shell' && t.status === 'running');
  if (!existsSync(payload.agent_transcript_path ?? '')) return null;
  const transcript = readFileSync(payload.agent_transcript_path, 'utf8');
  if (handedIn(transcript)) return null;
  const files = launched(transcript);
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

  const until = Date.now() + holdMs;
  for (;;) {
    const done = own.map((t) => t.id).filter((id) => ending(files.get(id)) !== null);
    if (done.length > 0) return told(done);
    if (Date.now() >= until) {
      return `后台命令 ${own.map((t) => t.id).join('、')} 仍在运行，会继续替你等：只回「续等」两个字结束本轮，不调用工具、不写进度。` +
        '只有它已远超预期时长时，才看一眼输出是否卡死。';
    }
    await sleep(pollMs);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  let raw = '';
  for await (const chunk of process.stdin) raw += chunk;
  let reason = null;
  try {
    reason = await hold(JSON.parse(raw));
  } catch (error) {
    process.stderr.write(`subagent_hold_stop: ${error?.message}\n`); // never keep an agent from stopping over our own fault
  }
  if (reason !== null) process.stdout.write(JSON.stringify({ decision: 'block', reason }));
}
