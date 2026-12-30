// How long a shell command makes its caller sit and wait: `sleep` in a loop (polling) or a long `sleep` on its own.
//
// Used by subagent_wait_slice.mjs to refuse such a call from a subagent: subagent_hold_stop.mjs waits for the
// subagent's own background commands at no token cost, while every polling round re-reads the whole context
// (2026-12-25: 3436 polling calls and about 185 h in 36 h). Judged per command segment (shell_segments.mjs), so a
// heredoc body, a quoted string or a script being written is not a wait. When the wait cannot be bounded from the
// text the loop counts as endless; when it is not clear that there is a wait at all, none is reported.

import { programWords } from './shell_inner.mjs';
import { exeName, segmentSpans, wordSpans } from './shell_segments.mjs';

/** Waits up to this long pass: a server coming up, a file lock being let go. */
export const SHORT_WAIT_S = 30;

/** The Bash tool's own limit when a call names none. */
const DEFAULT_TIMEOUT_S = 120;

const UNIT_S = { s: 1, m: 60, h: 3600, d: 86400 };

/** @param {string | undefined} word `5`, `0.5`, `2m`. @returns {number | null} */
function seconds(word) {
  const m = /^['"]?(\d+(?:\.\d+)?)([smhd]?)['"]?$/.exec(word ?? '');
  return m === null ? null : Number(m[1]) * (UNIT_S[m[2]] ?? 1);
}

/** The offsets of [text] that run detached: `( ... ) &` and `{ ...; } &`. @returns {[number, number][]} */
function detachedGroups(text) {
  const out = [];
  const open = [];
  let quote = null;
  for (let i = 0; i < text.length; i++) {
    const ch = text[i];
    if (quote !== null) {
      if (ch === '\\' && quote === '"') i += 1;
      else if (ch === quote) quote = null;
    } else if (ch === '\\') i += 1;
    else if (ch === "'" || ch === '"') quote = ch;
    else if (ch === '(' || (ch === '{' && /\s/.test(text[i + 1] ?? ''))) open.push(i);
    else if (ch === ')' || (ch === '}' && /[\s;]/.test(text[i - 1] ?? ''))) {
      const from = open.pop();
      if (from !== undefined && /^(?:\s*\d?>{1,2}(?:&\d|\s*[^\s&;|]+))*\s*&(?![&>])/.test(text.slice(i + 1))) out.push([from, i]);
    }
  }
  return out;
}

/** How often a `for` loop runs, or null when the text does not say. @param {string} head */
function forCount(head) {
  const seq = /\$\(\s*seq\s+(\d+)(?:\s+(\d+))?(?:\s+(\d+))?/.exec(head) ?? /\{(\d+)\.\.(\d+)\}/.exec(head);
  if (seq !== null) {
    const n = seq.slice(1).filter((x) => x !== undefined).map(Number);
    if (n.length === 1) return n[0];
    const [from, to, step] = n.length === 3 ? [n[0], n[2], n[1]] : [n[0], n[1], 1];
    return Math.max(0, Math.floor((to - from) / Math.max(step, 1)) + 1);
  }
  const arith = /^for\s*\(\(.*<\s*(=?)\s*(\d+)/.exec(head);
  if (arith !== null) return Number(arith[2]) + (arith[1] ? 1 : 0);
  const list = /^for\s+\w+\s+in\s+(.+)$/.exec(head)?.[1];
  return list !== undefined && !/[$*?`]/.test(list) ? wordSpans(list).length : null;
}

/** `timeout <duration>` standing before the command of [segment], in seconds. */
function ownTimeout(segment, commandAt) {
  const before = wordSpans(segment).filter((w) => w.start < commandAt).map((w) => w.text);
  const at = before.findIndex((w) => /^g?timeout$/.test(exeName(w)));
  if (at === -1) return Infinity;
  for (let i = at + 1; i < before.length; i++) {
    if (/^(?:-[ks]|--signal|--kill-after)$/.test(before[i])) i += 1;
    else if (!before[i].startsWith('-')) return seconds(before[i]) ?? Infinity;
  }
  return Infinity;
}

/** The script a segment hands to another shell (`bash -c "..."`, `ssh host "..."`), or null. */
function innerScript(words) {
  const exe = exeName(words[0]?.text ?? '');
  let script;
  if (exe === 'bash' || exe === 'sh') {
    const at = words.findIndex((w, i) => i > 0 && /^-[a-z]*c$/.test(w.text));
    if (at !== -1) script = words[at + 1]?.text;
  } else if (exe === 'ssh') script = words.at(-1)?.text;
  const quoted = /^(['"])([\s\S]*)\1$/.exec(script ?? '');
  if (quoted === null) return null;
  return quoted[1] === '"' ? quoted[2].replace(/\\(["\\$`])/g, '$1') : quoted[2];
}

/** @param {string} command Bash. @returns {number} Seconds, `Infinity` for a loop without an end of its own. */
function bashWait(command) {
  const detached = detachedGroups(command);
  /** Open loops: how often each runs, and what was waited in it so far. */
  const loops = [];
  let total = 0;
  const add = (s) => {
    if (loops.length > 0) loops.at(-1).waited += s;
    else total += s;
  };
  for (const segment of segmentSpans(command)) {
    const words = segment.text.replace(/^(?:(?:[({!]|do|then|else|if|elif|time)\s*(?=\s|\())*\s*[({]?\s*/, '');
    const background = /^\s*&(?!&)/.test(command.slice(segment.end));
    const loop = /^(until|while|for)\b/.exec(words)?.[1];
    if (loop !== undefined) {
      // `while read` and a `for` over things found at run time do work per item; a `sleep` there paces it.
      const perItem = /^while\s+(?:IFS=\S*\s+)?read\b/.test(words);
      loops.push({ times: loop === 'for' ? forCount(words) ?? 1 : perItem ? 1 : Infinity, waited: 0 });
      if (loop === 'for') continue;
    } else if (/^done\b/.test(words)) {
      const ended = loops.pop();
      if (ended !== undefined && !background && ended.waited > 0) add(ended.waited * ended.times);
      continue;
    }
    if (background || detached.some(([from, to]) => segment.start >= from && segment.start < to)) continue;
    const run = programWords(segment.text);
    if (run.length === 0) continue;
    const inner = innerScript(run);
    if (inner !== null) add(Math.min(bashWait(inner), ownTimeout(segment.text, run[0].start)));
    else if (exeName(run[0].text) === 'sleep') {
      const parts = run.slice(1).map((w) => seconds(w.text.replace(/\)+$/, ''))).filter((s) => s !== null);
      add(parts.reduce((a, b) => a + b, 0) || 1); // `sleep $n`: some wait, unknown how long
    }
  }
  return loops.reduceRight((inner, l) => (l.waited + inner > 0 ? (l.waited + inner) * l.times : 0), 0) + total;
}

/** @param {string} command PowerShell. @returns {number} */
function powershellWait(command) {
  const code = command.replace(/@(['"])\r?\n[\s\S]*?\r?\n\1@/g, "''").replace(/'[^']*'|"(?:`.|[^"`])*"/g, "''");
  if (/\b(?:while|until)\b[\s\S]*\bstart-sleep\b/i.test(code)) return Infinity;
  let total = 0;
  for (const m of code.matchAll(/(?:^|[;|{(\n]|&&)\s*(?:start-sleep|sleep)\s+(-m\w*\s+)?(?:-s\w*\s+)?(\d+(?:\.\d+)?)/gi)) {
    total += Number(m[2]) / (m[1] ? 1000 : 1);
  }
  return total;
}

/**
 * The seconds a foreground call spends only waiting, when that is more than [SHORT_WAIT_S]; null otherwise.
 * @param {string} toolName `Bash` or `PowerShell`.
 * @param {{ command?: unknown, timeout?: unknown, run_in_background?: unknown }} input
 * @returns {number | null}
 */
export function foregroundWait(toolName, input) {
  if (input.run_in_background === true || typeof input.command !== 'string') return null;
  if (!/\bsleep\b/i.test(input.command)) return null;
  const waits = toolName === 'PowerShell' ? powershellWait(input.command) : bashWait(input.command);
  const limit = typeof input.timeout === 'number' ? input.timeout / 1000 : DEFAULT_TIMEOUT_S;
  const s = Math.min(waits, limit);
  return s > SHORT_WAIT_S ? s : null;
}
