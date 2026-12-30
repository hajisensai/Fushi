// Every command a command line starts, however deep it stands: behind a
// wrapper (`xargs -n1 dart test`, `find . -exec dart {} +`, `melos exec --
// "flutter test"`), in the text a shell is handed (`bash -c '...'`), in a
// substitution (`out=$(dart test)`), in a PowerShell block. The wrappers and
// shells are data: `dartTests` of heavy_commands.json, from
// fushi/tool/test_flow/heavy_dart_test.dart.
import { baseName, commandWords, exeName, segmentSpans, wordSpans } from './shell_segments.mjs';

/**
 * @typedef {{
 *   start: number,         where its command word is in the line
 *   words: import('./shell_segments.mjs').Span[],
 *   prefix: string,        what stands before it and runs it: `env A=1 nice -n 5 `
 *   quote: string,         the quotes around it, outermost first: '' none, `'`, `"`
 *   input: boolean,        a wrapper appends words to it
 *   first: boolean,        it is its segment's own command word: a `cd` there moves the shell
 * }} Command
 */

const quoted = (word) => /^(['"])([\s\S]*)\1$/.exec(word);

/** Where the bracket closing the one before [from] is, or the end of [text]: quotes are skipped. */
function closing(text, from, open, close) {
  let depth = 1;
  let quote = null;
  for (let i = from; i < text.length; i += 1) {
    const ch = text[i];
    if (quote === "'") {
      if (ch === "'") quote = null;
    } else if (ch === '\\') {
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

/** [words] of [body] with a command word that is a substitution, `$(which dart)`, in one piece. */
function wholeFirst(body, words) {
  const open = /^"?\$\(/.exec(words[0]?.text ?? '');
  if (open === null) return words;
  const { start } = words[0];
  let end = closing(body, start + open[0].length, '(', ')') + 1;
  if (open[0].startsWith('"') && body[end] === '"') end += 1;
  return [{ text: body.slice(start, end), start, end }, ...words.filter((w) => w.start >= end)];
}

/** The insides of [text]'s `$(...)`, `<(...)`, backquotes and, in PowerShell, `{...}`: not those in single quotes. */
function insides(text, powershell) {
  const out = [];
  let double = false;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i];
    if (ch === '\\' && !powershell) {
      i += 1;
    } else if (ch === "'" && !double) {
      const end = text.indexOf("'", i + 1);
      if (end < 0) break;
      i = end;
    } else if (ch === '"') {
      double = !double;
    } else {
      let end = -1;
      let start = i + 2;
      if (/^(?:\$|<|>)\((?!\()/.test(text.slice(i, i + 3))) {
        end = closing(text, start, '(', ')');
      } else if (powershell && ch === '{' && !double) {
        start = i + 1;
        end = closing(text, start, '{', '}');
      } else if (!powershell && ch === '`') {
        start = i + 1;
        const at = text.indexOf('`', start);
        end = at < 0 ? text.length : at;
      }
      if (end >= 0) {
        out.push({ start, end });
        i = end;
      }
    }
  }
  return out;
}

/**
 * The commands [command] starts, in the order of the line, each once.
 * @param {string} command
 * @param {{ wrappers: object, shells: object, powershell?: boolean }} how
 * @returns {Command[]}
 */
export function commandsIn(command, { wrappers, shells, powershell = false }) {
  /** @type {Map<number, Command>} */
  const found = new Map();

  const text = (body, base, prefix, quote, ps, top) => {
    for (const s of segmentSpans(body)) one(s.text, base + s.start, prefix, quote, false, ps, top);
  };

  const one = (body, base, prefix, quote, input, ps, first) => {
    for (const { start, end } of insides(body, ps)) {
      text(body.slice(start, end), base + start, '', quote, ps, false);
    }
    const words = wholeFirst(body, commandWords(body, { keepFvm: true }));
    if (words.length === 0) return;
    const before = prefix + body.slice(0, words[0].start);
    const from = (i, more = input) =>
      one(body.slice(words[i].start), base + words[i].start, before, quote, more, ps, false);
    // PowerShell: `$out = dart test`.
    if (ps && words.length > 2 && /^\$(?!env:)/i.test(words[0].text) && words[1].text === '=') return from(2);
    const exe = exeName(words[0].text);

    const flags = Object.hasOwn(shells, exe) ? shells[exe] : null;
    if (flags !== null) {
      const at = words.findIndex((w, i) => i > 0 && flags.includes(w.text.toLowerCase()));
      if (at > 0 && at + 1 < words.length) {
        const operand = words[at + 1].text;
        const said = quoted(operand);
        // A batch file has no process of its own: `cmd /c build.cmd` is the command.
        const batch = exe === 'cmd' && /\.(?:bat|cmd)$/i.test(operand) && !['flutter', 'dart', 'fvm'].includes(exeName(operand));
        if (said !== null) {
          const inner = base + words[at + 1].start + 1;
          return text(said[2], inner, before, quote + said[1], /^(powershell|pwsh)$/.test(exe), false);
        }
        if (!batch) return from(at + 1);
      }
    }

    // `dart x/ensure_native_libs.dart ... -- <command>`, `dart run melos ...`
    const lead = exe === 'dart' ? words.findIndex((w, i) => i > 0 && w.text !== 'run' && !w.text.startsWith('-')) : 0;
    const name = lead > 0 ? baseName(words[lead].text) : exe;
    const wrapper = Object.hasOwn(wrappers, name) ? wrappers[name] : null;
    if (wrapper !== null) {
      let i = lead + 1;
      if (wrapper.after.length > 0) {
        const at = words.findIndex((w, j) => j >= i && wrapper.after.includes(w.text));
        i = at < 0 ? words.length : at + 1;
      } else {
        while (i < words.length && words[i].text.startsWith('-')) i += wrapper.valueOptions.includes(words[i].text) ? 2 : 1;
        i += wrapper.skip;
      }
      if (i < words.length) {
        const said = quoted(words[i].text);
        // One word that is a whole command line: melos and watch hand it to a shell.
        if (said !== null && /\s/.test(said[2]) && wordSpans(said[2]).length > 1 && !/[\\/]/.test(wordSpans(said[2])[0].text)) {
          return text(said[2], base + words[i].start + 1, before, quote + said[1], ps, false);
        }
        return from(i, input || wrapper.input);
      }
    }

    const start = base + words[0].start;
    if (!found.has(start)) {
      found.set(start, { start, words, prefix: before, quote, input, first });
    }
  };

  text(command, 0, '', '', powershell, true);
  return [...found.values()].sort((a, b) => a.start - b.start);
}
