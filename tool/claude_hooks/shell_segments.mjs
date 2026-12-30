// Shared shell-command parsing for the Claude Code hooks in this directory
// (require_heavy_lease.mjs, subagent_wait_slice.mjs): split a Bash /
// PowerShell command line into its command segments, each segment into its
// words, and name the command each segment runs.
//
// Both hooks judge "what does this segment run", never "does this text occur
// somewhere in the command": a regex over the whole command line matched
// `wc -l a.dart heavy.dart`, a quoted grep pattern or a heredoc body as if
// they were runs (2026-11-21 false denials; 2026-11-30 `--wait-max-min=10`
// inserted into a `wc` / `sed` command). Node built-ins only: the wait-slice
// hook installs a copy of itself and of this file into ~/.claude/hooks/.

/**
 * @typedef {{ text: string, start: number, end: number }} Span
 *   A piece of the command line; `text === command.slice(start, end)`.
 */

/**
 * Splits a shell command line into its command segments at `&&`, `||`, `;`,
 * `|`, `&` and newlines that stand outside quotes, and drops heredoc bodies.
 * Each segment keeps its offsets in [command] so a caller can edit the
 * original text at a word it found.
 *
 * @param {string} command
 * @returns {Span[]}
 */
export function segmentSpans(command) {
  /** @type {Span[]} */
  const segments = [];
  /** @type {string[]} */
  const pendingHeredocs = [];
  let start = 0;
  let quote = null; // "'" | '"' | null
  let i = 0;
  const push = (end) => {
    const raw = command.slice(start, end);
    const lead = raw.length - raw.trimStart().length;
    const text = raw.trim();
    if (text.length > 0) segments.push({ text, start: start + lead, end: start + lead + text.length });
  };
  while (i < command.length) {
    const ch = command[i];
    if (quote !== null) {
      if (ch === '\\' && quote === '"' && i + 1 < command.length) {
        i += 2;
        continue;
      }
      if (ch === quote) quote = null;
      i += 1;
      continue;
    }
    if (ch === '\\' && i + 1 < command.length && command[i + 1] !== '\n') {
      i += 2;
      continue;
    }
    if (ch === "'" || ch === '"') {
      quote = ch;
      i += 1;
      continue;
    }
    // A comment beginning a new word hides everything until the next
    // physical line, including separators and quoted text in the comment.
    if (ch === '#' && (i === start || /\s/.test(command[i - 1]))) {
      push(i);
      const nl = command.indexOf('\n', i);
      i = start = nl < 0 ? command.length : nl;
      continue;
    }
    if (ch === '<' && command.startsWith('<<', i) && !command.startsWith('<<<', i)) {
      const m = /^<<-?\s*(?:'([^']+)'|"([^"]+)"|\\?([A-Za-z_][\w]*))/.exec(command.slice(i));
      if (m) {
        pendingHeredocs.push(m[1] ?? m[2] ?? m[3]);
        i += m[0].length;
        continue;
      }
    }
    if (ch === '\n') {
      push(i);
      i += 1;
      // Heredoc bodies are data for the command, not commands of their own.
      while (pendingHeredocs.length > 0) {
        const delimiter = pendingHeredocs.shift();
        while (i < command.length) {
          const end = command.indexOf('\n', i);
          const line = command.slice(i, end === -1 ? command.length : end);
          i = end === -1 ? command.length : end + 1;
          if (line.replace(/^\t+/, '').replace(/\r$/, '') === delimiter) break;
        }
      }
      start = i;
      continue;
    }
    if (command.startsWith('&&', i) || command.startsWith('||', i)) {
      push(i);
      i += 2;
      start = i;
      continue;
    }
    // A lone `&` ends a background command in Bash; `2>&1` / `>&2` are
    // redirections and a segment-leading `&` is PowerShell's call operator.
    const redirect = ch === '&' && (command[i - 1] === '>' || command[i - 1] === '<');
    const callOperator = ch === '&' && command.slice(start, i).trim().length === 0;
    if (ch === ';' || ch === '|' || (ch === '&' && !redirect && !callOperator)) {
      push(i);
      i += 1;
      start = i;
      continue;
    }
    i += 1;
  }
  push(command.length);
  return segments;
}

/**
 * The command segments of [command] as text (see [segmentSpans]).
 * @param {string} command
 * @returns {string[]}
 */
export function splitSegments(command) {
  return segmentSpans(command).map((s) => s.text);
}

/**
 * Whitespace-separated words of one segment with their offsets in it, quotes
 * kept on the word they belong to so `"C:/Program Files/flutter/bin/flutter"`
 * stays one word.
 *
 * @param {string} segment
 * @returns {Span[]}
 */
export function wordSpans(segment) {
  /** @type {Span[]} */
  const out = [];
  const re = /(?:"(?:\\.|[^"\\])*"|'[^']*'|\S)+/g;
  for (let m = re.exec(segment); m !== null; m = re.exec(segment)) {
    out.push({ text: m[0], start: m.index, end: m.index + m[0].length });
  }
  return out;
}

/**
 * Base name without directory, quotes or a `.bat` / `.cmd` / `.exe` / `.ps1`
 * extension, lower-cased: `"D:/flutter/bin/dart.bat"` -> `dart`.
 * @param {string} token
 * @returns {string}
 */
export function exeName(token) {
  return baseName(token).replace(/\.(bat|cmd|exe|ps1)$/, '');
}

/**
 * Base name without directory or quotes, lower-cased.
 * @param {string} token
 * @returns {string}
 */
export function baseName(token) {
  const bare = token.replace(/^['"]|['"]$/g, '').replace(/\\/g, '/');
  return bare.split('/').pop().toLowerCase();
}

/** Words that run what follows them, in this shell. */
const PREFIX_WORDS = new Set([
  '!', '{', 'if', 'elif', 'then', 'else', 'while', 'until', 'do', 'nohup', 'exec', 'command',
]);

/**
 * The words of one segment from its command word on. What stands before it
 * and runs it as it is -- a leading PowerShell call operator `&`, `VAR=x`
 * prefixes, `(`, a shell keyword, `f() {`, `time` / `nohup` / `exec` / `env` /
 * `timeout <duration>` -- is dropped, and `fvm <tool>` is read as `<tool>`.
 *
 * @param {string} segment
 * @param {{ keepFvm?: boolean }} [options] Keep a toolchain selector in the executed argv.
 * @returns {Span[]}
 */
export function commandWords(segment, { keepFvm = false } = {}) {
  const all = wordSpans(segment);
  let i = 0;
  if (all[i]?.text === '&') i += 1;
  while (i < all.length) {
    const word = all[i];
    if (/^\(+/.test(word.text)) {
      const text = word.text.replace(/^\(+/, '');
      if (text.length === 0) i += 1;
      else all[i] = { text, start: word.end - text.length, end: word.end };
    } else if (word.text === 'timeout') {
      i += 1;
      while (i < all.length && all[i].text.startsWith('-')) i += /^-[ks]$/.test(all[i].text) ? 2 : 1;
      i += 1;
    } else if (word.text === 'env' || word.text === 'time') {
      i += 1;
      while (i < all.length && all[i].text.startsWith('-')) i += /^-[uCfo]$/.test(all[i].text) ? 2 : 1;
    } else if (word.text === 'function') {
      i += 2;
    } else if (PREFIX_WORDS.has(word.text) || /^\w+=/.test(word.text) || /^[\w-]+\(\)\{?$/.test(word.text)) {
      i += 1;
    } else {
      break;
    }
  }
  if (!keepFvm && i < all.length - 1 && exeName(all[i].text) === 'fvm') i += 1;
  return all.slice(i);
}

/**
 * Where a segment runs `fushi/tool/heavy.dart`: the command word is `dart`
 * (bare or a path to dart / dart.bat / dart.exe) and its first argument,
 * after an optional `run`, is a path whose file name is `heavy.dart`.
 * Returns heavy.dart's word and heavy.dart's own flags (up to its `--`), or
 * null when the segment runs anything else.
 *
 * @param {string} segment
 * @returns {{ script: Span, ownArgs: string[] } | null}
 */
export function heavyRunIn(segment) {
  const words = commandWords(segment);
  if (words.length < 2 || exeName(words[0].text) !== 'dart') return null;
  let at = 1;
  if (words[at].text === 'run') at += 1;
  const script = words[at];
  if (script === undefined || baseName(script.text) !== 'heavy.dart') return null;
  const ownArgs = [];
  for (const w of words.slice(at + 1)) {
    if (w.text === '--') break;
    ownArgs.push(w.text);
  }
  return { script, ownArgs };
}
