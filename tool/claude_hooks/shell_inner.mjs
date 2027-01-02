// Every command a command line starts, however deep it stands: behind a
// wrapper (`timeout 60 dart test`, `xargs -n1 dart test`, `find . -exec dart
// {} +`, `melos exec -- "flutter test"`), in the text a shell is handed
// (`bash -c '...'`, a heredoc, `echo ... | bash`), in a substitution
// (`out=$(dart test)`), in a PowerShell block. The wrappers and shells are
// data: `dartTests` of heavy_commands.json, from
// fushi/tool/test_flow/heavy_dart_test.dart.
import { readFileSync } from 'node:fs';

import {
  baseName, closing, commandWords, exeName, isRedirect, redirectLength, segmentSpans, wordSpans,
} from './shell_segments.mjs';

/** The one list (gen_heavy_commands.dart). */
export const LIST = JSON.parse(readFileSync(new URL('./heavy_commands.json', import.meta.url), 'utf8'));

const own = (map, name) => (Object.hasOwn(map, name) ? map[name] : null);
const bareWord = (word) => word.replace(/^['"]|['"]$/g, '').replace(/\)+$/, '');

/** node's own options that take the next word as their value. */
const NODE_VALUE_OPTIONS = new Set([
  '-r', '--require', '--import', '--loader', '--experimental-loader', '-C', '--conditions',
]);
/** node options that do not execute a script file argument. */
const NODE_NON_SCRIPT_OPTIONS = new Set([
  '-e', '--eval', '-p', '--print', '-c', '--check', '-h', '--help', '-v', '--version', '--test',
]);
const CLIENT_EXE = /^client-(?:heavy|dist_test)-[0-9a-f]{24}(?:\.exe)?$/;
const READ_VALUE_OPTIONS = new Set(['-p', '-d', '-n', '-N', '-t', '-u', '-i', '-a']);

/** Removes shell quotes and backslash escapes from a variable assignment's RHS, keeping spaces and `$VAR`. */
function unquoteShellValue(raw) {
  let out = '';
  let quote = null;
  for (let i = 0; i < raw.length; i += 1) {
    const ch = raw[i];
    if (quote === "'") {
      if (ch === "'") quote = null;
      else out += ch;
    } else if (quote === '"') {
      if (ch === '\\' && i + 1 < raw.length && /["\\$`\n]/.test(raw[i + 1])) {
        if (raw[i + 1] !== '\n') out += raw[i + 1];
        i += 1;
      } else if (ch === '"') {
        quote = null;
      } else {
        out += ch;
      }
    } else if (ch === "'" || ch === '"') {
      quote = ch;
    } else if (ch === '\\' && i + 1 < raw.length) {
      if (raw[i + 1] !== '\n') out += raw[i + 1];
      i += 1;
    } else {
      out += ch;
    }
  }
  return out;
}

/** Parses `NAME=value` or `NAME+=value` from a raw shell word, or null. */
function assignEntry(word) {
  const m = /^([A-Za-z_]\w*)(\+?=)([\s\S]*)$/.exec(word);
  if (m === null) return null;
  return m[2] === '+='
    ? { name: m[1], append: true, value: '' }
    : { name: m[1], append: false, value: unquoteShellValue(m[3]) };
}

/** Skips leading `node` and its options; returns the index of the script word, or -1. */
function nodeScriptIndex(tokens, { allowVarExe = false } = {}) {
  if (tokens.length === 0) return -1;
  if (exeName(tokens[0]) !== 'node' && !(allowVarExe && /[$`]/.test(tokens[0]))) return 0;
  let i = 1;
  while (i < tokens.length && tokens[i].startsWith('-')) {
    const opt = tokens[i];
    if (opt === '--') return i + 1;
    const flag = opt.includes('=') ? opt.slice(0, opt.indexOf('=')) : opt;
    if (NODE_NON_SCRIPT_OPTIONS.has(flag)) return -1;
    i += !opt.includes('=') && NODE_VALUE_OPTIONS.has(opt) ? 2 : 1;
  }
  return i;
}

/** Whether [tokens] invoke `heavy_exec.mjs` (behind `node` or directly). */
export function isHeavyExecInvocation(tokens, { requireCommand = true, allowVarExe = false } = {}) {
  if (tokens.length === 0) return false;
  const idx = nodeScriptIndex(tokens, { allowVarExe });
  if (idx < 0 || idx >= tokens.length) return false;
  if (baseName(tokens[idx]) !== 'heavy_exec.mjs') return false;
  const rest = tokens.slice(idx + 1);
  if (rest[0] === '--projects' || rest.includes('--help')) return false;
  return requireCommand
    ? rest.some((w) => !w.startsWith('--'))
    : rest.every((w) => w.startsWith('--'));
}

/** Whether [tokens] invoke `heavy_client.mjs heavy -- ...` or a compiled `client-heavy-* -- ...`. */
export function isHeavyClientInvocation(tokens, { prefixOnly = false, allowVarExe = false } = {}) {
  if (tokens.length === 0) return false;
  let rest = null;
  if (CLIENT_EXE.test(baseName(tokens[0]))) {
    rest = tokens.slice(1);
  } else {
    const idx = nodeScriptIndex(tokens, { allowVarExe });
    if (idx > 0 && idx + 1 < tokens.length && baseName(tokens[idx]) === 'heavy_client.mjs') {
      const target = tokens[idx + 1];
      if (target === 'heavy' || (!prefixOnly && target === 'dist_test')) {
        rest = tokens.slice(idx + 2);
      }
    }
  }
  if (rest === null) return false;
  const sep = rest.indexOf('--');
  if (sep < 0) return false;
  const ownOpts = rest.slice(0, sep);
  if (ownOpts.some((w) => w === '--status' || w === '--help' || w.startsWith('--stats') || w.startsWith('--replay'))) {
    return false;
  }
  return prefixOnly ? sep === rest.length - 1 : sep < rest.length - 1;
}

/** Whether [tokens] are a `dart ... heavy.dart ... --` prefix waiting for a command after `--`. */
function isHeavyDartPrefix(tokens) {
  let i = 0;
  if (exeName(tokens[0] ?? '') === 'fvm') i = 1;
  if (i >= tokens.length) return false;
  if (exeName(tokens[i]) !== 'dart' && !/[$`]/.test(tokens[i])) return false;
  i += 1;
  while (i < tokens.length && tokens[i].startsWith('-')) {
    i += LIST.dartTests.valueOptions.includes(tokens[i]) ? 2 : 1;
  }
  if (tokens[i] === 'run') {
    i += 1;
    while (i < tokens.length && tokens[i].startsWith('-')) {
      i += LIST.dartTests.valueOptions.includes(tokens[i]) ? 2 : 1;
    }
  }
  if (i >= tokens.length || baseName(tokens[i]) !== 'heavy.dart') return false;
  const rest = tokens.slice(i + 1);
  const sep = rest.indexOf('--');
  if (sep < 0 || sep !== rest.length - 1) return false;
  const ownOpts = rest.slice(0, sep);
  return !ownOpts.some((w) => w === '--status' || w === '--help' || w.startsWith('--stats') || w.startsWith('--replay'));
}

/** Whether a shell variable value expands to a scheduler prefix (`dart tool/heavy.dart --`, `node .../heavy_exec.mjs`, ...). */
export function isSchedulerPrefix(value) {
  if (typeof value !== 'string' || !value.trim()) return false;
  const tokens = commandWords(value, { keepFvm: true }).map((w) => bareWord(w.text));
  if (tokens.length === 0) return false;
  return isHeavyDartPrefix(tokens) ||
    isHeavyExecInvocation(tokens, { requireCommand: false, allowVarExe: true }) ||
    isHeavyClientInvocation(tokens, { prefixOnly: true, allowVarExe: true });
}

/** [said], the words of a command as it reads them, with those of [rawWords] that are one variable of [vars] expanded
 * as POSIX does it, quoted or not. [said] itself when none is: the command is then what the line says, whatever else
 * the line sets. */
export function expandCommandWords(rawWords, vars, said) {
  const isKnown = (w) => {
    const m = /^(?:\$\{?([A-Za-z_]\w*)\}?|"\$\{?([A-Za-z_]\w*)\}?")$/.exec(w.text);
    return m !== null && vars.has(m[1] ?? m[2]);
  };
  if (!rawWords.some(isKnown)) return said;
  const out = [];
  for (const [i, { text: raw }] of rawWords.entries()) {
    const unquoted = /^\$\{?([A-Za-z_]\w*)\}?$/.exec(raw);
    if (unquoted !== null && vars.has(unquoted[1])) {
      const val = vars.get(unquoted[1]).value;
      for (const part of wordSpans(val)) out.push(bareWord(part.text));
      continue;
    }
    const dquoted = /^"\$\{?([A-Za-z_]\w*)\}?"$/.exec(raw);
    if (dquoted !== null && vars.has(dquoted[1])) {
      out.push(vars.get(dquoted[1]).value);
      continue;
    }
    out.push(said[i]);
  }
  return out;
}

function exportedOnly(vars) {
  const out = new Map();
  for (const [k, v] of vars) if (v.exported) out.set(k, v);
  return out;
}

/** Updates [vars] from shell variable assignments / unset / loop / read statements in one segment. */
function updateScopeVars(body, words, vars) {
  if (words.length === 0) {
    for (const w of wordSpans(body)) {
      const a = assignEntry(w.text);
      if (a === null) continue;
      if (a.append) vars.delete(a.name);
      else vars.set(a.name, { value: a.value, exported: vars.get(a.name)?.exported ?? false });
    }
    return;
  }
  const cmd = words[0].text;
  if (cmd === 'unset') {
    for (const w of words.slice(1)) {
      if (!w.text.startsWith('-')) vars.delete(bareWord(w.text));
    }
  } else if (cmd === 'for' || cmd === 'select') {
    const name = words[1]?.text;
    if (name && /^[A-Za-z_]\w*$/.test(name)) vars.delete(name);
  } else if (cmd === 'read') {
    for (let i = 1; i < words.length; i += 1) {
      const w = words[i].text;
      if (w.startsWith('-')) {
        if (READ_VALUE_OPTIONS.has(w)) i += 1;
        continue;
      }
      if (/^[A-Za-z_]\w*$/.test(w)) vars.delete(w);
    }
  } else if (/^(?:export|declare|typeset|local|readonly)$/.test(cmd)) {
    const exportsVar = cmd === 'export' ||
      ((cmd === 'declare' || cmd === 'typeset') && words.slice(1).some((w) => /^-[a-zA-Z]*x/.test(w.text)));
    for (const w of words.slice(1)) {
      if (w.text.startsWith('-')) continue;
      const a = assignEntry(w.text);
      if (a !== null) {
        if (a.append) vars.delete(a.name);
        else vars.set(a.name, { value: a.value, exported: exportsVar || (vars.get(a.name)?.exported ?? false) });
      } else if (exportsVar && /^[A-Za-z_]\w*$/.test(w.text) && vars.has(w.text)) {
        vars.set(w.text, { ...vars.get(w.text), exported: true });
      }
    }
  }
}

/**
 * @typedef {{
 *   start: number,         where its command word is in the line
 *   words: import('./shell_segments.mjs').Span[],
 *   prefix: string,        what stands before it and runs it: `env A=1 nice -n 5 `
 *   assigned: [string, string][],   the variables set for it alone, by whatever stands around it, outermost first
 *   quote: string,         the quotes around it, outermost first: '' none, `'`, `"`
 *   input: boolean,        a wrapper appends words to it
 *   vars: Map<string, { value: string, exported: boolean }>,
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
      // `-xec`: every letter an option. `-eo <mode> -c`: the last one may take a value.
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

/** What a shell without a script and without a text option reads: `{ start, end, mark, literal, body }` in [line], where
 * [mark] is the quote around it and [body] how it reads as commands. */
function fed(line, segment, words, before) {
  const out = segment.heredocs.map(({ start, end, literal }) => ({ start, end, mark: '', literal }));
  const add = (w, start) => {
    const said = quoted(w.text);
    if (said !== null) {
      out.push({ start: start + said.at, end: start + said.at + said.text.length, mark: said.mark, literal: said.mark === "'" });
    }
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
    if (exe === 'cat') out.push(...before.heredocs.map(({ start, end, literal }) => ({ start, end, mark: '', literal })));
    if (exe === 'echo' || exe === 'printf') {
      const said = argv(from.slice(1)).filter((w) => !/^-[neE]+$/.test(w.text));
      const bare = said.filter((w) => !add(w, before.start + w.start));
      // `echo dart test | bash`: the words are the text.
      if (bare.length === said.length && bare.length > 0) {
        out.push({ start: before.start + bare[0].start, end: before.start + bare.at(-1).end, mark: '"', literal: false });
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

  const text = (body, base, prefix, assigned, quote, ps, outerVars) => {
    const segments = segmentSpans(body, { powershell: ps });
    const scopeVars = new Map(outerVars);
    segments.forEach((s, i) => {
      one(s.text, base + s.start, prefix, assigned, quote, false, ps, (words) => fed(body, s, words, segments[i - 1])
        .map((f) => ({ ...f, start: base + f.start })), scopeVars);
      // The shell fills in a heredoc before the program gets it.
      for (const h of s.heredocs.filter((x) => !x.literal)) {
        const inner = body.slice(h.start, h.end);
        for (const { start, end } of insides(inner, false)) {
          text(inner.slice(start, end), base + h.start + start, '', assigned, quote, false, scopeVars);
        }
      }
    });
  };

  const one = (body, base, prefix, outer, quote, input, ps, reads, scopeVars) => {
    for (const { start, end } of insides(body, ps)) {
      // The shell fills these in before it sets the command's own variables.
      text(body.slice(start, end), base + start, '', outer, quote, ps, scopeVars);
    }
    const mine = [];
    const words = commandWords(body, { keepFvm: true, powershell: ps, assigned: mine });
    const assigned = [...outer, ...mine];
    if (!ps) updateScopeVars(body, words, scopeVars);
    if (words.length === 0) return;
    const before = prefix + body.slice(0, words[0].start);
    const from = (i, more = input, nextVars = scopeVars) => {
      const at = words[i].start;
      one(body.slice(at), base + at, before + body.slice(words[0].start, at), assigned, quote, more, ps,
        (w) => reads(w.map((x) => ({ ...x, start: x.start + at, end: x.end + at }))), nextVars);
    };
    // What the shell takes out of one word and reads as commands.
    const within = (word, shellPs = ps, sameShell = false) => {
      const said = quoted(word.text);
      const childVars = sameShell || said.mark === '"' ? scopeVars : exportedOnly(scopeVars);
      return text(said.text, base + word.start + said.at, before + body.slice(words[0].start, word.start), assigned,
        quote + said.mark, shellPs, childVars);
    };
    // PowerShell: `$out = dart test`, `[void](...)`.
    if (ps && words.length > 2 && /^\$(?!env:)/i.test(words[0].text) && words[1].text === '=') return from(2);
    // `$SUDO dart test`: a variable in front of the tool, perhaps empty.
    // Skip splitting when the variable is known in this command to hold a scheduler prefix (`dart tool/heavy.dart --`, ...).
    if (!ps && /^"?\$\{?\w+\}?"?$/.test(words[0].text) && ['dart', 'flutter', 'fvm'].includes(exeName(words[1]?.text ?? ''))) {
      const unquoted = /^\$\{?([A-Za-z_]\w*)\}?$/.exec(words[0].text);
      const dquoted = /^"\$\{?([A-Za-z_]\w*)\}?"$/.exec(words[0].text);
      const varName = unquoted?.[1] ?? dquoted?.[1];
      const known = varName === undefined ? undefined : scopeVars.get(varName);
      const isKnownPrefix = known !== undefined && isSchedulerPrefix(known.value) &&
        (unquoted !== null || wordSpans(known.value).length === 1);
      if (!isKnownPrefix) return from(1);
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
            text(f.body, f.start, before + body.slice(words[0].start), assigned, quote + f.mark, false,
              f.literal ? exportedOnly(scopeVars) : scopeVars);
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
        if (wrapper.line && said !== null && wordSpans(said.text).length > 1) {
          return within(words[i], ps, exe === 'eval');
        }
        return from(i, input || wrapper.input);
      }
    }

    const start = base + words[0].start;
    if (!found.has(start)) {
      found.set(start, { start, words, prefix: before, assigned, quote, input, vars: new Map(scopeVars) });
    }
  };

  text(command, 0, '', [], '', powershell, new Map());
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
