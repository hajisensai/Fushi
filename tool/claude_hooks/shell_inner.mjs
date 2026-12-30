// Every command a command line starts, however deep it stands: behind a
// wrapper (`timeout 60 dart test`, `xargs -n1 dart test`, `find . -exec dart
// {} +`, `melos exec -- "flutter test"`), in the text a shell is handed
// (`bash -c '...'`, a heredoc, `echo ... | bash`), in a substitution
// (`out=$(dart test)`), in a PowerShell block. The wrappers and shells are
// data: `dartTests` of heavy_commands.json, from
// fushi/tool/test_flow/heavy_dart_test.dart.
import { readFileSync } from 'node:fs';

import {
  baseName, closing, commandWords, exeName, heavyRunIn, isRedirect, redirectLength, segmentSpans, wordSpans,
} from './shell_segments.mjs';

/** The one list (gen_heavy_commands.dart). */
export const LIST = JSON.parse(readFileSync(new URL('./heavy_commands.json', import.meta.url), 'utf8'));

const own = (map, name) => (Object.hasOwn(map, name) ? map[name] : null);

/**
 * @typedef {{
 *   start: number,         where its command word is in the line
 *   words: import('./shell_segments.mjs').Span[],
 *   prefix: string,        what stands before it and runs it: `env A=1 nice -n 5 `
 *   assigned: [string, string][],   the variables set for it alone, by whatever stands around it, outermost first
 *   quote: string,         the quotes around it, outermost first: '' none, `'`, `"`
 *   input: boolean,        a wrapper appends words to it
 * }} Command
 */

/** A word that is one quoted text; `at`: where the text starts in it. */
function quoted(word) {
  const m = /^(\$?)(['"])([\s\S]*)\2$/.exec(word);
  return m === null ? null : { mark: m[2], text: m[3], at: m[1].length + 1 };
}

/** The word of [words] that is the option after which [shell]'s text comes, or -1. */
function textOption(shell, words) {
  for (let i = 1; i < words.length; i += 1) {
    const { text } = words[i];
    const said = text.toLowerCase();
    if (shell.text.includes(text) || shell.text.includes(said)) return i;
    if (shell.abbreviated) {
      // `-Com`: any beginning of the name, behind options with values of their own.
      if (said.length > 1 && shell.text.some((o) => o.startsWith(said))) return i;
    } else if (shell.valueOptions.includes(text)) {
      i += 1;
    } else if (!/^[-+/]/.test(text)) {
      return -1; // a script or a program: what follows is its own
    } else if (shell.clusters && /^-[a-z]+$/i.test(text) && shell.text.some((o) => text.includes(o[1]))) {
      // `-xec`: every letter an option. `-eo pipefail -c`: the last one may take a value.
      return i;
    } else if (shell.clusters && shell.valueOptions.includes(`-${text.at(-1)}`)) {
      i += 1;
    }
  }
  return -1;
}

/** Where what the wrapper [how], itself at word [at], runs begins; the number of words when it runs nothing. */
function behind(how, words, at) {
  let i = at + 1;
  if (how.after.length > 0) {
    const found = words.findIndex((w, j) => j >= i && how.after.includes(w.text));
    return found < 0 ? words.length : found + 1;
  }
  for (; i < words.length && words[i].text.startsWith('-'); i += how.valueOptions.includes(words[i].text) ? 2 : 1) {
    if (how.asks.includes(words[i].text)) return words.length;
  }
  return i + how.skip;
}

/** [words] with no redirections: what the program gets. */
function argv(words) {
  const out = [];
  for (let i = 0; i < words.length; ) {
    if (isRedirect(words[i].text)) i += redirectLength(words.slice(i));
    else out.push(words[i++]);
  }
  return out;
}

/** The insides of [text]'s `$(...)`, `<(...)`, backquotes and, in PowerShell, `(...)` and `{...}`: not those in single
 * quotes. */
function insides(text, powershell) {
  const out = [];
  let double = false;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i];
    if (ch === (powershell ? '`' : '\\')) {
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
        end = closing(text, start, '(', ')', { powershell });
      } else if (powershell && (ch === '{' || ch === '(') && !double) {
        start = i + 1;
        end = closing(text, start, ch, ch === '{' ? '}' : ')', { powershell });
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

/** What a shell without a script and without a text option reads: `{ start, end, mark, body }` in [line], where [mark]
 * is the quote around it and [body] how it reads as commands. */
function fed(line, segment, words, before) {
  const out = segment.heredocs.map(({ start, end }) => ({ start, end, mark: '' }));
  const add = (w, start) => {
    const said = quoted(w.text);
    if (said !== null) out.push({ start: start + said.at, end: start + said.at + said.text.length, mark: said.mark });
    return said !== null;
  };
  // `<<< "dart test"`, `<<<"dart test"`.
  const at = words.findIndex((w) => w.text.startsWith('<<<'));
  if (at >= 0) {
    const w = words[at].text === '<<<' ? words[at + 1] : { ...words[at], text: words[at].text.slice(3), start: words[at].start + 3 };
    if (w !== undefined) add(w, segment.start + w.start);
  }
  if (segment.piped && before !== undefined) {
    const from = commandWords(before.text);
    const exe = exeName(from[0]?.text ?? '');
    if (exe === 'cat') out.push(...before.heredocs.map(({ start, end }) => ({ start, end, mark: '' })));
    if (exe === 'echo' || exe === 'printf') {
      const said = argv(from.slice(1)).filter((w) => !/^-[neE]+$/.test(w.text));
      const bare = said.filter((w) => !add(w, before.start + w.start));
      // `echo dart test | bash`: the words are the text.
      if (bare.length === said.length && bare.length > 0) {
        out.push({ start: before.start + bare[0].start, end: before.start + bare.at(-1).end, mark: '"' });
      }
    }
  }
  return out.map((o) => {
    const body = line.slice(o.start, o.end);
    // `printf 'cd x\ndart test\n'`: as long as before, so that places in it stay.
    return { ...o, body: o.mark === '' ? body : body.replace(/\\n/g, ' \n') };
  });
}

/**
 * The commands [command] starts, in the order of the line, each once.
 * @param {string} command
 * @param {{ powershell?: boolean }} [options]
 * @returns {Command[]}
 */
export function commandsIn(command, { powershell = false } = {}) {
  const { wrappers, shells } = LIST.dartTests;
  /** @type {Map<number, Command>} */
  const found = new Map();

  const text = (body, base, prefix, assigned, quote, ps) => {
    const segments = segmentSpans(body, { powershell: ps });
    segments.forEach((s, i) => {
      one(s.text, base + s.start, prefix, assigned, quote, false, ps, (words) => fed(body, s, words, segments[i - 1])
        .map((f) => ({ ...f, start: base + f.start })));
      // The shell fills in a heredoc before the program gets it.
      for (const h of s.heredocs.filter((x) => !x.literal)) {
        const inner = body.slice(h.start, h.end);
        for (const { start, end } of insides(inner, false)) text(inner.slice(start, end), base + h.start + start, '', assigned, quote, false);
      }
    });
  };

  const one = (body, base, prefix, outer, quote, input, ps, reads) => {
    for (const { start, end } of insides(body, ps)) {
      // The shell fills these in before it sets the command's own variables.
      text(body.slice(start, end), base + start, '', outer, quote, ps);
    }
    const mine = [];
    const words = commandWords(body, { keepFvm: true, powershell: ps, assigned: mine });
    const assigned = [...outer, ...mine];
    if (words.length === 0) return;
    const before = prefix + body.slice(0, words[0].start);
    const from = (i, more = input) => {
      const at = words[i].start;
      one(body.slice(at), base + at, before + body.slice(words[0].start, at), assigned, quote, more, ps,
        (w) => reads(w.map((x) => ({ ...x, start: x.start + at, end: x.end + at }))));
    };
    // What the shell takes out of one word and reads as commands.
    const within = (word, shellPs = ps) => {
      const said = quoted(word.text);
      return text(said.text, base + word.start + said.at, before + body.slice(words[0].start, word.start), assigned,
        quote + said.mark, shellPs);
    };
    // PowerShell: `$out = dart test`, `[void](...)`.
    if (ps && words.length > 2 && /^\$(?!env:)/i.test(words[0].text) && words[1].text === '=') return from(2);
    // `$SUDO dart test`: a variable in front of the tool, perhaps empty.
    if (!ps && /^"?\$\{?\w+\}?"?$/.test(words[0].text) && ['dart', 'flutter', 'fvm'].includes(exeName(words[1]?.text ?? ''))) {
      return from(1);
    }
    const exe = exeName(words[0].text);

    const shell = own(shells, exe);
    if (shell !== null) {
      const at = textOption(shell, words);
      // `bash -c -e '...'`: the text is the first word that is no option.
      const operand = at < 0 ? -1 : words.findIndex((w, i) => i > at && !(shell.clusters && w.text.startsWith('-')));
      if (operand > 0) {
        const said = words[operand].text;
        // A batch file has no process of its own: `cmd /c build.cmd` is the command.
        const batch = exe === 'cmd' && /\.(?:bat|cmd)$/i.test(said) && !['flutter', 'dart', 'fvm'].includes(exeName(said));
        if (quoted(said) !== null) return within(words[operand], shell.abbreviated);
        if (!batch) return from(operand);
      } else if (shell.reads) {
        const args = argv(words).slice(1)
          .filter((w, i, all) => !/^[-+]/.test(w.text) && !shell.valueOptions.some((o) => all[i - 1]?.text.endsWith(o.slice(1))));
        if (args.length === 0 || words.some((w) => w.text === '-s')) {
          for (const f of reads(words)) {
            text(f.body, f.start, before + body.slice(words[0].start), assigned, quote + f.mark, false);
          }
        }
      }
    }

    // `dart x/ensure_native_libs.dart ... -- <command>`, `dart run melos ...`
    const lead = exe === 'dart' ? words.findIndex((w, i) => i > 0 && w.text !== 'run' && !w.text.startsWith('-')) : 0;
    const wrapper = own(wrappers, lead > 0 ? baseName(words[lead].text) : exe);
    if (wrapper !== null) {
      const i = behind(wrapper, words, Math.max(lead, 0));
      if (i < words.length) {
        const said = quoted(words[i].text);
        // One word that is a whole command line: melos, watch and eval hand it to a shell.
        if (wrapper.line && said !== null && wordSpans(said.text).length > 1) return within(words[i]);
        return from(i, input || wrapper.input);
      }
    }

    const start = base + words[0].start;
    if (!found.has(start)) found.set(start, { start, words, prefix: before, assigned, quote, input });
  };

  text(command, 0, '', [], '', powershell);
  return [...found.values()].sort((a, b) => a.start - b.start);
}

/**
 * The words of what [segment] runs in this shell: past the wrappers that start it as they were told to
 * (`timeout 60 nohup sleep 5` -> `sleep 5`), not those that find or read what to run.
 * @param {string} segment
 * @param {{ keepFvm?: boolean }} [options]
 * @returns {import('./shell_segments.mjs').Span[]}
 */
export function programWords(segment, options) {
  let words = commandWords(segment, options);
  for (;;) {
    const how = words.length === 0 ? null : own(LIST.dartTests.wrappers, exeName(words[0].text));
    if (how === null || how.input || how.after.length > 0) return words;
    const i = behind(how, words, 0);
    if (i >= words.length) return words;
    const at = words[i].start;
    words = commandWords(segment.slice(at), options).map((w) => ({ ...w, start: w.start + at, end: w.end + at }));
  }
}

/** [command] with every `heavy.dart` run in it that [wants] it (by heavy.dart's own flags) given [flag]; null: none. */
export function withHeavyFlag(command, flag, wants, options) {
  const at = commandsIn(command, options)
    .map((c) => ({ start: c.start, run: heavyRunIn(command.slice(c.start, c.start + c.words.at(-1).end - c.words[0].start)) }))
    .filter(({ run }) => run !== null && wants(run.ownArgs))
    .map(({ start, run }) => start + run.script.end);
  if (at.length === 0) return null;
  return at.reduceRight((out, i) => `${out.slice(0, i)} ${flag}${out.slice(i)}`, command);
}
