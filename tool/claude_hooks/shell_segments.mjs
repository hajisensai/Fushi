// Shared shell-command parsing for the Claude Code hooks in this directory
// (require_heavy_lease.mjs, subagent_wait_slice.mjs): split a Bash /
// PowerShell command line into its command segments, each segment into its
// words, and name the command each segment runs.
//
// Both hooks judge "what does this segment run", never "does this text occur
// somewhere in the command": a regex over the whole command line matched
// `wc -l a.dart heavy.dart`, a quoted grep pattern or a heredoc body as if
// they were runs (2026-11-21 false denials; 2026-11-30 `--wait-max-min=10`
// inserted into a `wc` / `sed` command). Node built-ins only: a copy of this
// file serves hooks of the user's own in ~/.claude/hooks/, and
// install_heavy_hooks.mjs keeps it as it is here.

/**
 * @typedef {{ text: string, start: number, end: number }} Span
 *   A piece of the command line; `text === command.slice(start, end)`.
 * @typedef {Span & { piped: boolean, heredocs: { start: number, end: number, literal: boolean }[] }} Segment
 *   `piped`: it reads what the segment before it writes. `heredocs`: the bodies it reads; `literal`: as they stand
 *   (the delimiter was quoted).
 */

/**
 * Splits a shell command line into its command segments at `&&`, `||`, `;`,
 * `|`, `&` and newlines that stand outside quotes, and drops heredoc bodies.
 * Each segment keeps its offsets in [command] so a caller can edit the
 * original text at a word it found. A line the shell joins to the next one
 * (`\` at its end, a backquote in PowerShell) does not end a segment. The same
 * character keeps the next one from meaning anything: `C:\x\;` ends one in
 * PowerShell, not in Bash.
 *
 * @param {string} command
 * @param {{ powershell?: boolean }} [options]
 * @returns {Segment[]}
 */
export function segmentSpans(command, { powershell = false } = {}) {
  /** @type {Segment[]} */
  const segments = [];
  /** @type {{ delimiter: string, literal: boolean, into: object[] }[]} */
  const pendingHeredocs = [];
  const escape = powershell ? '`' : '\\';
  let heredocs = [];
  let piped = false;
  let start = 0;
  let quote = null; // "'" | '"' | null
  let i = 0;
  const push = (end) => {
    const raw = command.slice(start, end);
    const lead = raw.length - raw.trimStart().length;
    const text = raw.trim();
    if (text.length > 0) {
      segments.push({ text, start: start + lead, end: start + lead + text.length, piped, heredocs });
      heredocs = [];
    }
    piped = false;
  };
  while (i < command.length) {
    const ch = command[i];
    if (quote !== null) {
      if (ch === escape && quote === '"' && i + 1 < command.length) {
        i += 2;
        continue;
      }
      if (ch === quote) quote = null;
      i += 1;
      continue;
    }
    if (ch === escape && /^\r?\n/.test(command.slice(i + 1, i + 3))) {
      i = command.indexOf('\n', i) + 1;
      continue;
    }
    if (ch === escape && i + 1 < command.length && command[i + 1] !== '\n') {
      i += 2;
      continue;
    }
    // Arithmetic: `$((1<<n))` begins no heredoc.
    if (!powershell && command.startsWith('$((', i)) {
      const end = closing(command, i + 3, '(', ')');
      if (command[end + 1] === ')') {
        i = end + 2;
        continue;
      }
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
    if (command.startsWith('<<<', i)) {
      i += 3;
      continue;
    }
    if (ch === '<' && command.startsWith('<<', i)) {
      const m = /^<<-?\s*(?:'([^']+)'|"([^"]+)"|\\?([A-Za-z_][\w]*))/.exec(command.slice(i));
      if (m) {
        const literal = m[3] === undefined || m[0].includes('\\');
        pendingHeredocs.push({ delimiter: m[1] ?? m[2] ?? m[3], literal, into: heredocs });
        i += m[0].length;
        continue;
      }
    }
    if (ch === '\n') {
      push(i);
      i += 1;
      // Heredoc bodies are data for the command, not commands of their own.
      while (pendingHeredocs.length > 0) {
        const { delimiter, literal, into } = pendingHeredocs.shift();
        const from = i;
        let to = command.length;
        while (i < command.length) {
          const end = command.indexOf('\n', i);
          const line = command.slice(i, end === -1 ? command.length : end);
          const at = i;
          i = end === -1 ? command.length : end + 1;
          if (line.replace(/^\t+/, '').replace(/\r$/, '') === delimiter) {
            to = at;
            break;
          }
        }
        into.push({ start: from, end: to, literal });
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
      piped = ch === '|';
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

/** Where the bracket closing the one before [from] is, or the end of [text]: quotes are skipped. */
export function closing(text, from, open, close, { powershell = false } = {}) {
  const escape = powershell ? '`' : '\\';
  let depth = 1;
  let quote = null;
  for (let i = from; i < text.length; i += 1) {
    const ch = text[i];
    if (quote === "'") {
      if (ch === "'") quote = null;
    } else if (ch === escape) {
      i += 1;
    } else if (quote === '"') {
      if (ch === '"') quote = null;
    } else if (ch === "'" || ch === '"') {
      quote = ch;
    } else if (ch === open) {
      depth += 1;
    } else if (ch === close && --depth === 0) {
      return i;
    }
  }
  return text.length;
}

/**
 * Words of one segment with their offsets in it, quotes kept on the word they
 * belong to so `"C:/Program Files/flutter/bin/flutter"` stays one word, and
 * so does a substitution, `$(which dart)`. A joined line end is no word.
 *
 * @param {string} segment
 * @param {{ powershell?: boolean }} [options]
 * @returns {Span[]}
 */
export function wordSpans(segment, { powershell = false } = {}) {
  /** @type {Span[]} */
  const out = [];
  const joined = powershell ? /^`\r?\n/ : /^\\\r?\n/;
  const text = powershell ? /^(?:'[^']*'|"(?:`[\s\S]|[^"`])*")/ : /^(?:'[^']*'|"(?:\\[\s\S]|[^"\\])*")/;
  const ends = (i) => i >= segment.length || /\s/.test(segment[i]) || joined.test(segment.slice(i, i + 3));
  // Past the piece of a word at [i]: a quoted text, a substitution or one character.
  const past = (i) => {
    if (segment[i] === "'" || segment[i] === '"') {
      const quoted = text.exec(segment.slice(i));
      if (quoted !== null) return i + quoted[0].length;
    } else if (segment.startsWith('$(', i)) {
      return Math.min(closing(segment, i + 2, '(', ')', { powershell }) + 1, segment.length);
    } else if (segment[i] === '`' && !powershell) {
      const end = segment.indexOf('`', i + 1);
      if (end > 0) return end + 1;
    }
    return i + 1;
  };
  for (let i = 0; i < segment.length; ) {
    if (ends(i)) {
      i += 1;
      continue;
    }
    const start = i;
    while (!ends(i)) i = past(i);
    out.push({ text: segment.slice(start, i), start, end: i });
  }
  return out;
}

/** A redirection without its target, at the start of a word: `2>&`, `>>`, `<<<`. Not `<(...)`. */
const REDIRECT = /^(?:\d+|&|\*)?(?:<<<|<<-?|<>|<&|>&|>>|>\||[<>])(?!\()/;

/** Whether [word] begins a redirection. */
export const isRedirect = (word) => REDIRECT.test(word);

/** [words] with a redirection a word of its own where it stands against one: `test>x.log`. */
function apart(words) {
  return words.flatMap((w) => {
    if (isRedirect(w.text)) return [w];
    const bare = w.text.replace(/'[^']*'|"(?:\\[\s\S]|[^"\\])*"|\$\([\s\S]*\)|\\./g, (m) => 'x'.repeat(m.length));
    const at = bare.search(/[<>](?!\()/);
    if (at <= 0) return [w];
    return [
      { text: w.text.slice(0, at), start: w.start, end: w.start + at },
      { text: w.text.slice(at), start: w.start + at, end: w.end },
    ];
  });
}

/**
 * How many words the redirection at the front of [words] takes: itself, and its target when that is a word of its own.
 * @param {Span[]} words
 */
export const redirectLength = ([first]) => (first.text.replace(REDIRECT, '') === '' ? 2 : 1);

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

/** The name and the value [word] gives a variable, or null: `A=1`, `A="b c"`, and `"A=1"` as `env` takes it. */
export function assignment(word) {
  const m = /^(\w+)\+?=([\s\S]*)$/.exec(word.replace(/['"\\]/g, ''));
  return m === null ? null : [m[1], m[2]];
}

/** The shell's own words in front of a command. The programs that run another one are data (shell_inner.mjs). */
const KEYWORDS = new Set(['!', '{', 'if', 'elif', 'then', 'else', 'while', 'until', 'do', 'coproc']);

/**
 * The words of one segment from its command word on. What the shell's
 * grammar allows before it -- a leading PowerShell call operator `&`, `VAR=x`
 * prefixes, redirections, `(`, a keyword, `f() {`, `case x in a)` -- is
 * dropped, and `fvm <tool>` is read as `<tool>`. A program that runs another
 * one (`timeout 60 dart test`) stays: shell_inner.mjs looks behind it.
 *
 * @param {string} segment
 * @param {{ keepFvm?: boolean, powershell?: boolean, assigned?: [string, string][] }} [options] keepFvm: keep a
 *   toolchain selector in the argv. assigned: given the `VAR=x` prefixes.
 * @returns {Span[]}
 */
export function commandWords(segment, { keepFvm = false, powershell = false, assigned = [] } = {}) {
  const all = apart(wordSpans(segment, { powershell }));
  let i = 0;
  if (all[i]?.text === '&') i += 1;
  while (i < all.length) {
    const word = all[i];
    const next = all[i + 1]?.text ?? '';
    if (/^\(\)\{?$/.test(word.text)) {
      i += 1; // of `f () {`
    } else if (/^\(+/.test(word.text)) {
      const text = word.text.replace(/^\(+/, '');
      if (text.length === 0) i += 1;
      else all[i] = { text, start: word.end - text.length, end: word.end };
    } else if (word.text === 'function') {
      i += 2;
    } else if (word.text === 'case') {
      const at = all.findIndex((w, j) => j > i && w.text === 'in');
      i = at < 0 ? all.length : at + 1;
    } else if (isRedirect(word.text)) {
      i += redirectLength(all.slice(i));
    } else if (assignment(word.text) !== null) {
      assigned.push(assignment(word.text));
      i += 1;
    } else if (KEYWORDS.has(word.text) || /^[\w-]+\(\)\{?$/.test(word.text)) {
      i += 1;
    } else if (/^[\w-]+$/.test(word.text) && /^\(\)\{?$/.test(next)) {
      i += 2; // `f () {`
    } else if (i + 1 < all.length && /^[^()]*\)$/.test(word.text)) {
      i += 1; // a pattern of a `case`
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
