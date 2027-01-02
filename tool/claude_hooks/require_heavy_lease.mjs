#!/usr/bin/env node
// Sends heavy work to the scheduler: the last step of command_hook.mjs for
// Claude Code (Bash / PowerShell), and the PreToolUse hook of Codex (--codex).
// Both inspect the same command registry and use the same runner. Codex
// rewrites only a single, literal shell invocation. Compound commands go
// back to the agent.
// See docs/agent/heavy-lease.md for installation and scope.

import { existsSync, readFileSync, statSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { applySessionEnvironment } from '../cloud_session/environment.mjs';
import { LIST, guestOperand, guestTarget, nativePath, rootOf, shellOnly } from './heavy_guest.mjs';
import { projectCommand, reviewProjects, withProjectNotices } from './heavy_projects.mjs';
import {
  commandsIn, expandCommandWords, isHeavyClientInvocation, isHeavyExecInvocation, programWords,
} from './shell_inner.mjs';
import { commandWords, exeName, segmentSpans, splitSegments } from './shell_segments.mjs';
import { staticPathToolInput } from './static_path.mjs';
import { SUBAGENT_FOREGROUND_TIMEOUT_MS, slicedToolInput } from './subagent_wait_slice.mjs';

export { splitSegments };

const RUNNER_PATH = fileURLToPath(new URL('./heavy_exec.mjs', import.meta.url));
const RUNNER = RUNNER_PATH.replace(/\\/g, '/');

const bare = (word) => word.replace(/^['"]|['"]$/g, '').replace(/\)+$/, '');

/** One step of an edit loop that compiles nothing, by the entry's own words: left alone. */
const isTargeted = (entry, args) => args.some((a) => entry.targetedOptions.includes(a.split('=')[0]));

/** Whether [verb] is one of the entry's; one with a `/` is a script, by the end of its path (HeavyCommand.runs). */
function runsVerb(entry, verb) {
  if (entry.verbs.length === 0 || entry.verbs.includes(verb)) return true;
  const path = `/${(verb ?? '').replace(/\\/g, '/')}`;
  return entry.verbs.some((v) => v.includes('/') && path.endsWith(`/${v}`));
}

/** The arguments before the shell's redirections. */
function beforeRedirect(args) {
  const at = args.findIndex((a) => /^\d*[<>]/.test(a) || a.startsWith('&>'));
  return at < 0 ? args : args.slice(0, at);
}

const listed = (map, key) => (Object.hasOwn(map, key) ? map[key] : []);

/** Whether [args] have an option by which [tool] does not end by itself. */
function endlessOption(tool, args) {
  const options = listed(LIST.endless.options, tool);
  return args.some((a, i) => {
    const at = a.indexOf('=');
    if (!options.includes(at < 0 ? a : a.slice(0, at))) return false;
    return !/^(?:false|\d+)$/.test(at < 0 ? args[i + 1] ?? '' : a.slice(at + 1));
  });
}

/** Whether a task's name says that it does not end by itself. */
function endlessTask(name) {
  const [first, ...rest] = name.split(/[:-]/);
  return [first, ...rest].some((w) => listed(LIST.endless.tasks, '*').includes(w)) ||
    rest.some((w) => listed(LIST.endless.tasks, first).includes(w));
}

/** The goals [args] name for a tool of LIST.goals, or null: an option says that none is built. */
function goalsIn(args, tool) {
  const goals = [];
  for (let i = 0; i < args.length; i += 1) {
    const a = args[i];
    if (!a.startsWith('-')) {
      // `CC=gcc` is a variable, a number the value of an option such as `-j 4`.
      if (!a.includes('=') && !/^\d+$/.test(a)) goals.push(a);
    } else if (tool.valueOptions.includes(a)) {
      i += 1;
    } else if (a.startsWith('--')) {
      if (tool.idleOptions.includes(a)) return null;
    } else {
      for (let k = 1; k < a.length; k += 1) {
        const flag = `-${a[k]}`;
        if (tool.idleOptions.includes(flag)) return null;
        if (tool.valueOptions.includes(flag)) {
          if (k === a.length - 1) i += 1;
          break;
        }
        if (tool.attachedOptions.includes(flag)) break;
      }
    }
  }
  return goals;
}

/** Whether [exe] with [args] comes to an end by itself, and builds or tests something on the way. */
function finiteWork(exe, args) {
  const name = exe.replace(/^(gradle|mvn)w$/, '$1');
  if (endlessOption('*', args) || endlessOption(name, args) ||
      listed(LIST.endless.tasks, name).includes(args[0])) return false;
  if (!Object.hasOwn(LIST.goals, name)) return true;
  const tool = LIST.goals[name];
  const goals = goalsIn(args, tool);
  if (goals === null) return false;
  // `:app:run`, `spring-boot:run`: the last part is the goal.
  const last = goals.map((g) => g.split(':').at(-1));
  if (last.some((g) => tool.endless.includes(g) || endlessTask(g))) return false;
  return goals.length === 0 || !goals.every((g) => tool.idle.includes(g));
}

/** Cross-project admission. This list permits local scheduling only.
 * Inspect leading task words, never match "test" in arbitrary arguments. */
export function workspaceRun(words) {
  const exe = exeName(words[0]);
  const patterns = Object.hasOwn(LIST.workspace, exe) ? LIST.workspace[exe] : undefined;
  if (patterns === undefined) return false;
  const args = beforeRedirect(words.slice(1));
  if (args.some((a) => /^(?:--(?:help|version|listTests|collect-only)|-[hV])(?:=|$)/.test(a))) return false;
  if (!finiteWork(exe, args)) return false;
  if (['npm', 'pnpm', 'yarn', 'bun', 'npx'].includes(exe)) {
    while (args[0]?.startsWith('-')) {
      const opt = args.shift();
      if (/^(?:--prefix|--workspace|-w|--filter|-F|-C|--dir|--cwd)$/.test(opt)) args.shift();
    }
    if (args[0] === 'run' || args[0] === 'run-script') args.shift();
    if (args.length === 0) return false;
    if (exe === 'npx') {
      if (!finiteWork(args[0], args.slice(1))) return false;
    } else {
      // What npm hands on stands after `--`; before it, `-w` names a workspace.
      const given = exe === 'npm' ? args.slice(args.indexOf('--') + 1 || args.length) : args.slice(1);
      if (endlessTask(args[0]) || endlessOption('script', given)) return false;
    }
  } else if (exe === 'mvn' || exe === 'mvnw') {
    return args.some((a) => patterns.includes(a));
  } else if (['python', 'python3', 'py'].includes(exe)) {
    while (/^(?:-[IBEsOSu]+|-3(?:\.\d+)?)$/.test(args[0])) args.shift();
  }
  if (patterns.length === 0) return true;
  return patterns.some((p) => p.split(' ').every((part, i) =>
    part.endsWith('*') ? args[i]?.startsWith(part.slice(0, -1)) : args[i] === part));
}

/** Cargo edit loops inside Fushi have a separate fast path. In other
 * checkouts even a filtered test can mean a cold dependency build. */
export function externalCargo(words, dir) {
  if (exeName(words[0]) !== 'cargo') return false;
  const operand = guestOperand(words);
  if (!operand) return false;
  if (dir === null || shellOnly(operand.file)) return true;
  const root = rootOf(path.dirname(path.resolve(dir, nativePath(operand.file))));
  return root === null || !existsSync(path.join(root, 'fushi', 'tool', 'heavy.dart'));
}

/** The in-tree quick CTest loop stays quick. A test filter elsewhere
 * can still need a full cloud configure/build/test from a cold checkout. */
export function externalCTest(words, dir) {
  if (exeName(words[0]) !== 'ctest' || !projectCommand(words)) return false;
  if (!dir) return true;
  const root = rootOf(dir);
  return !!root && !existsSync(path.join(root, 'fushi', 'tool', 'heavy.dart'));
}

/** The heavy_commands.json entry the words run, or null. */
export function heavyEntry(words) {
  const exe = exeName(words[0]);
  const args = words.slice(1);
  const own = beforeRedirect(args);
  if (own.some((a) => a === '--help' || a === '-h' || a === '--version')) return null;
  if (['gradle','gradlew'].includes(exe) && own.some((a) => ['--status','--stop','-v'].includes(a))) return null;
  // `flutter -d linux test`: the option's value is no verb.
  const valued = exe === 'dart' || exe === 'flutter' ? LIST.dartTests.valueOptions : [];
  const verb = own.find((a, i) => !/^[-+]/.test(a) && !valued.includes(own[i - 1]))?.toLowerCase();
  for (const entry of LIST.commands) {
    if (!entry.exe.includes(exe)) continue;
    if (entry.firstArg !== null && own[0] !== entry.firstArg) continue;
    if (!runsVerb(entry, verb)) continue;
    if (!finiteWork(exe, own)) return null;
    return isTargeted(entry, own) ? null : entry;
  }
  return dartTest(words) ?? scriptEntry(words[0], own, LIST.scripts);
}

/** The form of LIST.dartTests by which [words] start Dart tests, or null: heavyDartTestOf of heavy_dart_test.dart. */
export function dartTest(words, { forms, fileSuffix, valueOptions } = LIST.dartTests) {
  const exe = exeName(words[0]);
  if (exe !== 'dart' && exe !== 'flutter') return null;
  const said = [];
  for (let i = 1; i < words.length; i += 1) {
    if (!words[i].startsWith('-')) said.push(words[i]);
    else if (valueOptions.includes(words[i])) i += 1;
  }
  const form = forms.find((f) => f.exe === exe && f.words.every((w, i) => w === said[i]));
  if (form !== undefined) return form;
  if (exe !== 'dart') return null;
  const file = path.posix.basename((said[said[0] === 'run' ? 1 : 0] ?? '').replace(/\\/g, '/').split('?')[0]);
  return file.endsWith(fileSuffix) && !LIST.clients.includes(file) ? { exe, words: [], kind: 'test' } : null;
}

/** Whether only the shell knows if [words] start Dart tests: `$DART test x`, `dart $f`, `xargs dart`. heavy_exec.mjs
 * is there when they are known, and runs what is no heavy work itself. Only a variable in the file's own name leaves it
 * open: `$W/tool/heavy.dart` and `$S/probe.dart` say what they are. */
function perhapsDartTest(words, input) {
  const fileOf = (w) => path.posix.basename(w.replaceAll('\\', '/'));
  // `${DART:-/usr/bin/dart}` ends in the bracket of its variable.
  const unknown = (w) => /[$`]/.test(fileOf(w)) || (/[$`]/.test(w) && /[})]$/.test(w));
  const known = (w) => w !== undefined && /\.dart$/.test(w) && !unknown(w) && dartTest(['dart', w]) === null;
  if (unknown(words[0])) return ['dart', 'flutter'].some((exe) => heavyEntry([exe, ...words.slice(1)]) !== null);
  if (exeName(words[0]) !== 'dart') return false;
  let i = 1;
  while (i < words.length && (words[i].startsWith('-') || (i === 1 && words[i] === 'run'))) {
    i += LIST.dartTests.valueOptions.includes(words[i]) ? 2 : 1;
  }
  if (i >= words.length) return input;
  // `dart $OPTIONS tool/x.dart`: a variable for the options. `xargs -I % dart %`: nothing but the mark.
  return (unknown(words[i]) && !known(words[i + 1])) || /^[^\w$`]+$/.test(words[i]);
}

function scriptEntry(program, own, entries) {
  const exe = exeName(program);
  const shell = ['bash', 'sh', 'powershell', 'pwsh'].includes(exe);
  let operand = program;
  if (shell) {
    for (let i = 0; i < own.length; i += 1) {
      if (!own[i].startsWith('-')) {
        operand = own[i];
        break;
      }
      if (/^-(c|command|enc.*|lc)$/i.test(own[i])) return null;
      if (/^-(ep|executionpolicy)$/i.test(own[i])) i += 1;
    }
  }
  const parts = operand.replace(/\\/g, '/').split('/').filter((p) => !['', '.', '..'].includes(p));
  if (!shell && !/\.(sh|ps1|bat|cmd)$/i.test(operand)) return null;
  for (const script of entries) {
    // As much of the path as was typed (heavy_commands.dart heavyScriptAt): from inside native/<crate>/, the name.
    const want = script.path.split('/');
    const n = Math.min(parts.length, want.length);
    const pattern = want.slice(-n).map((p) => p.split('*').map(escapeRegExp).join('[^/]*')).join('/');
    if (n > 0 && new RegExp(`^${pattern}$`).test(parts.slice(-n).join('/'))) return script;
  }
  return null;
}

const escapeRegExp = (s) => s.replace(/[.+?^${}()|[\]\\]/g, '\\$&');

/** Only other repositories' ordinary build wrappers. A checkout's own
 * shell scripts may already acquire a lease for just part of the script. */
export function workspaceScript(words, dir) {
  const exe = exeName(words[0]);
  if (words.some((w) => ['--version', '--help', '-h'].includes(w)) || endlessOption('*', words)) return false;
  let operand = words[0];
  if (['bash','sh','powershell','pwsh','python','python3','py','cmd'].includes(exe)) {
    let i = 1;
    while (i < words.length && (/^-/.test(words[i]) || (exe === 'cmd' && /^\/\/?[dcs]$/i.test(words[i])))) {
      if (/^-(c|command|enc.*|lc|m)$/i.test(words[i])) return false;
      if (/^-(ep|executionpolicy)$/i.test(words[i])) i++;
      i++;
    }
    operand = words[i];
  }
  if (!operand || !/\.(sh|bat|cmd|ps1|py)$/i.test(operand)) return false;
  const file = '/' + operand.replaceAll('\\', '/').toLowerCase();
  if (!LIST.workspaceScripts.some((name) => file.endsWith('/' + name))) return false;
  if (dir === null || shellOnly(operand)) return true;
  const root = rootOf(path.dirname(path.resolve(dir, nativePath(operand))));
  return !root || !existsSync(path.join(root, 'fushi', 'tool', 'heavy.dart'));
}

/** An already scheduled run needs only the SDK and session configuration
 * on a new cloud shell. No such prefix on the desktop or inside a worker. */
function sessionClient(words) {
  const first = words[0] ?? '';
  if (exeName(first) === 'dart' || /[$`]/.test(first)) {
    let i = 1;
    while (i < words.length && words[i].startsWith('-')) {
      i += LIST.dartTests.valueOptions.includes(words[i]) ? 2 : 1;
    }
    if (words[i] === 'run') {
      i += 1;
      while (i < words.length && words[i].startsWith('-')) {
        i += LIST.dartTests.valueOptions.includes(words[i]) ? 2 : 1;
      }
    }
    const script = words[i];
    if (script && LIST.clients.includes(path.posix.basename(script.replaceAll('\\', '/')))) {
      return script.endsWith('heavy.dart') ? words.slice(i + 1).includes('--') : !words.slice(i + 1).includes('--help');
    }
    if (exeName(first) !== 'dart') return false;
  }
  return scriptEntry(words[0], words.slice(1), LIST.self) !== null;
}

/** Whether [words] put a command through the scheduler by hand, as this hook's own answers spell it: `heavy_exec.mjs`
 * behind `node` and its options (or directly), `heavy_client.mjs heavy -- ...`, or a compiled `client-heavy-* -- ...`.
 * Not `--projects list`. */
function callsRunner(words) {
  return isHeavyExecInvocation(words, { requireCommand: true, allowVarExe: true }) ||
    isHeavyClientInvocation(words, { prefixOnly: false, allowVarExe: true });
}

/** Where [segment]'s words leave the shell that was in [dir] (null: not known). */
function dirAfter(words, dir) {
  if (!['cd', 'pushd', 'set-location', 'sl', 'chdir'].includes(words[0].toLowerCase())) return dir;
  const to = words.slice(1).find((w) => !/^-/.test(w));
  if (to === undefined || shellOnly(to)) return null;
  const native = nativePath(to);
  if (path.isAbsolute(native)) return native;
  return dir === null ? null : path.resolve(dir, native);
}

/** Whether [words] in [dir] is heavy work of another registered repository. One that only the shell can place counts:
 * heavy_exec.mjs is there when it runs, and runs what is none itself. */
function isGuestRun(words, dir) {
  const operand = guestOperand(words);
  if (operand === null) return false;
  const placed = path.isAbsolute(nativePath(operand.file));
  if (shellOnly(operand.file) || (dir === null && !placed)) return true;
  return guestTarget(words, dir ?? '/') !== null;
}

/** Which of the variables [assigned] to a run (the last one of a name counts) has it skip the scheduler, or null; CI
 * only for this repository's own tools: `CI=1 npm test` elsewhere is how a project's tests are asked for. */
function skipsScheduler(assigned, own) {
  const is = new Map([...assigned].map(([name, value]) => [name.toUpperCase(), value]));
  if (is.get('FUSHI_HEAVY')?.toLowerCase() === 'off') return 'FUSHI_HEAVY';
  if (own && is.get('CI') === 'true') return 'CI';
  return ['FUSHI_HEAVY_LEASE', 'DIST_CHECKOUT'].find((name) => is.get(name)) ?? null;
}

/** [set] after [said] ([text]): what the rest of the line, and the scripts it starts, are given. */
function keepSet(set, said, text) {
  if (said[0] === 'unset') for (const name of said.slice(1)) set.delete(name);
  if (/^(?:export|set|declare|typeset|\$env:.*)$/i.test(said[0])) {
    for (const [, name, value] of text.matchAll(/(\w+)\s*=\s*['"]?([\w./:-]*)/g)) set.set(name, value);
  }
}

const textOf = (command, { start, words }) => command.slice(start, start + words.at(-1).end - words[0].start);

/** The heavy runs in [command], started in [cwd]: where their command words are, and what about the line decides how
 * they are rewritten. `skips`: the variable typed to keep the run out of the scheduler.
 * [given]: the variables it is started with. */
export function bareHeavyRuns(command, cwd = process.cwd(), session = false, powershell = false, given = []) {
  if (typeof command !== 'string' || command.length === 0) return [];
  const found = [];
  let dir = cwd;
  // Set for the rest of the line. A quoted example is no assignment, and one command's own prefix is not another's.
  const set = new Map(given);
  for (const c of commandsIn(command, { powershell })) {
    const { words } = c;
    const text = textOf(command, c);
    if (powershell && /^["']/.test(words[0].text) && !/&\s*$/.test(c.prefix)) continue;
    const said = words.map((w) => bare(w.text));
    keepSet(set, said, text);
    dir = dirAfter(said, dir);
    const expanded = powershell ? said : expandCommandWords(words, c.vars, said);
    const tool = exeName(expanded[0] ?? '') === 'fvm' ? expanded.slice(1) : expanded;
    if (!tool.length) continue;
    const client = sessionClient(tool);
    const entered = client || callsRunner(tool);
    const own = entered ? null : (heavyEntry(tool) ?? (perhapsDartTest(tool, c.input) ? {} : null));
    const heavy = !entered && (own !== null || workspaceRun(tool) || workspaceScript(tool, dir) || externalCargo(tool, dir) ||
      externalCTest(tool, dir) || isGuestRun(tool, dir));
    const skips = heavy || entered ? skipsScheduler([...set, ...c.assigned], own !== null || entered) : null;
    if (!heavy && skips === null && !(session && client)) continue;
    found.push({
      at: c.start,
      text,
      envOnly: session && client,
      dir,
      words: tool,
      quote: c.quote,
      skips,
      literal: !c.prefix.trim() && c.quote === '' && tool === said,
    });
  }
  return found;
}

/** The scripts [command] writes itself, by name: `cat > x.sh <<'EOF'`, `tee x.sh <<'EOF'`. */
function writtenScripts(command) {
  const out = new Map();
  for (const s of segmentSpans(command)) {
    if (s.heredocs.length === 0) continue;
    const words = commandWords(s.text).map((w) => w.text);
    const at = words.findIndex((w) => /^1?>>?\|?(?![&>])/.test(w));
    const glued = words[at]?.replace(/^1?>>?\|?/, '');
    const name = at >= 0 ? glued || words[at + 1] : exeName(words[0] ?? '') === 'tee' ? words.slice(1).find((w) => !/^[-<]/.test(w)) : undefined;
    if (name !== undefined) out.set(path.posix.normalize(bare(name)), command.slice(s.heredocs[0].start, s.heredocs[0].end));
  }
  return out;
}

/** The heavy runs a script of the agent's own (written for the moment, in no list) starts bare or with the scheduler
 * switched off (`skips`), with their lines. Its commands are its text: nothing about `bash x.sh` says what it runs.
 * Another repository's scripts are its own affair, and one that enters the scheduler anywhere is taken to know how,
 * but not to switch it off. [written]: those the same command writes. [given]: the variables it is started with. */
export function scriptRuns(words, dir, written = new Map(), given = []) {
  const shell = ['bash', 'sh', 'zsh', 'dash', 'source', '.'].includes(words[0].toLowerCase());
  const operand = shell ? words.slice(1).find((w) => !w.startsWith('-')) : words[0];
  if (operand === undefined || !/\.(?:sh|bash|ps1)$/i.test(operand)) return [];
  if (words.slice(1).some((w) => shell && /^-\w*[cn]$/.test(w))) return [];
  const now = written.get(path.posix.normalize(operand));
  if (now !== undefined) return bareIn(now, operand, dir ?? undefined, given);
  if (dir === null || shellOnly(operand)) return [];
  const file = path.resolve(dir, nativePath(operand));
  const root = rootOf(path.dirname(file));
  if (root !== null && !existsSync(path.join(root, 'fushi', 'tool', 'heavy.dart'))) return [];
  if (root !== null) {
    // One the repository lists says there how it enters. By its whole path: `x.sh` is no `tool/claude_hooks/*`.
    const at = path.relative(root, file).split(path.sep).join('/');
    const listed = (glob) => new RegExp(`^${glob.split('*').map(escapeRegExp).join('[^/]*')}$`).test(at);
    if (at.startsWith('third_party/') || LIST.known.some(listed)) return [];
  }
  if (!existsSync(file) || statSync(file).size > 256 * 1024) return [];
  return bareIn(readFileSync(file, 'utf8'), operand, dir, given);
}

function bareIn(body, name, dir, given) {
  const enters = /heavy(?:_exec\.mjs|_enter\.(?:sh|ps1)|\.dart)/.test(body);
  return bareHeavyRuns(body, dir, false, /\.ps1$/i.test(name), given)
    // `gradle) ...` is a pattern of a `case`.
    .filter((r) => !/^[^\s(]+\)(?:\s|$)/.test(r.text) && (r.skips !== null ||
      (!enters && ['test', 'analyze', 'build'].includes(heavyEntry(r.words)?.kind))))
    .map((r) => ({ file: name, line: body.slice(0, r.at).split('\n').length, text: r.text, skips: r.skips }));
}

/** The first bare heavy run, or null. */
export function findBareHeavyCommand(command, cwd) {
  return bareHeavyRuns(command, cwd)[0]?.text ?? null;
}

/** [command] with its bare heavy runs going through the scheduler, or null when it has none. */
export function rerouted(command, { runner = RUNNER, cwd, session = false, powershell = false } = {}) {
  return wrapRuns(command, bareHeavyRuns(command, cwd, session, powershell), runner);
}

function wrapRuns(command, runs, runner, local) {
  if (runs.length === 0) return null;
  let out = command;
  for (let i = runs.length - 1; i >= 0; i--) {
    const { at, envOnly, quote } = runs[i];
    const pin = local?.has(i) ? ' --project-local' : '';
    // Inside the text of an inner shell: no quotes (cmd.exe knows but one kind), unless the runner's path needs some.
    const q = quote === '' ? '"' : /^[\w./:@+-]+$/.test(runner) ? '' : quote === '"' ? "'" : '"';
    out = `${out.slice(0, at)}node ${q}${runner}${q}${envOnly ? ' --session-env' : pin} ${out.slice(at)}`;
  }
  return out;
}

/** Only a direct, literal invocation is eligible for a Codex rewrite.
 * A shell prefix, expansion, operator, second command or redirection must
 * go back through a fresh tool call. A match inside quotes is not proof. */
export function singleInvocation(command) {
  if (!command || /[\r\n\u0000-\u001f|&;<>$`%!#(){}^]/.test(command)) return false;
  // One bare or quoted literal per argument. A quote escaped by Bash or
  // PowerShell, a glob or a command substitution is never transparent.
  const simple = /^(?:[\p{L}\p{N}_./:\\=+,@-]+|"[\p{L}\p{N} _./:\\=+,@-]+"|'[\p{L}\p{N} _./:\\=+,@-]+')$/u;
  const words = programWords(command, { keepFvm: true });
  return words.length > 0 && words[0].start === command.length - command.trimStart().length &&
    words.every((w) => simple.test(w.text) && !w.text.endsWith('\\"')) &&
    !words[0].text.includes('=') && !/^["']/.test(words[0].text) &&
    !words.some((w) => w.text.startsWith('@')) &&
    !/[\r\n"$`]/.test(RUNNER);
}

/** The hook's answer to a PreToolUse payload, or null: the call stays as it is. */
export function answer(payload, { codex = false, env = {}, inspect } = {}) {
  if (env.CI === 'true' || env.FUSHI_HEAVY?.toLowerCase() === 'off' ||
      env.FUSHI_HEAVY_LEASE || env.DIST_CHECKOUT) return null;
  if (payload?.hook_event_name && payload.hook_event_name !== 'PreToolUse') return null;
  const input = payload?.tool_input;
  if (input === null || typeof input !== 'object') return null;
  if (payload.tool_name !== 'Bash' && payload.tool_name !== 'PowerShell') return null;
  // A quoted first word in PowerShell is an expression. The invocation
  // operator (&) is required to run it. Codex calls Windows shell tools Bash.
  const powershell = payload.tool_name === 'PowerShell' || (codex && process.platform === 'win32');
  const subagent = typeof payload.agent_id === 'string' && payload.agent_id.length > 0;
  const effective = { ...env };
  const session = codex && applySessionEnvironment(RUNNER_PATH, effective);
  const cwd = typeof payload.cwd === 'string' ? payload.cwd : undefined;
  const runs = bareHeavyRuns(input.command, cwd, session, powershell);
  const skips = runs.find((r) => r.skips !== null);
  if (skips !== undefined) return refuse(skipReason(skips));
  const bareScript = scriptIn(input.command, cwd, powershell);
  if (bareScript !== null) return refuse(bareScript);
  if (!runs.length) return null;
  const review = inspect?.(runs, effective);
  const command = wrapRuns(input.command, runs, RUNNER, review?.local);
  return withProjectNotices(rewrite(payload, codex, command), review?.notices, RUNNER, subagent);
}

const refuse = (why) => ({
  hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: why },
});

function skipReason({ skips, text }) {
  return `不能在命令里用 ${skips}=… 绕过调度器（docs/agent/heavy-lease.md「不许手敲绕过」）：\n${text}\n` +
    `去掉这个变量，其余原样重发，会自动进调度器排队。按原因选替代：\n` +
    '- 要重跑已经绿过的：dart tool/heavy.dart --no-cache -- <原命令>\n' +
    '- 不想久等：dart tool/heavy.dart --wait-max-min=N -- <原命令>，等不到退 75\n' +
    '- 卡住或调度器连不上（退 71 / 76）：把 dart tool/heavy.dart --status 和末尾输出写进回报，不要绕开\n' +
    '- 测调度器自身：在测试里给被测代码传环境（SchedClient.connect(environment: …)、heavy_entry_fixture.dart），不在命令行上设';
}

/** Why the first script [command] runs may not run as it is, or null. */
function scriptIn(command, cwd = process.cwd(), powershell = false) {
  if (typeof command !== 'string' || !/\.(?:sh|bash|ps1)\b/i.test(command)) return null;
  const written = writtenScripts(command);
  let dir = cwd;
  const set = new Map();
  for (const c of commandsIn(command, { powershell })) {
    const said = c.words.map((w) => bare(w.text));
    keepSet(set, said, textOf(command, c));
    dir = dirAfter(said, dir);
    const [run] = scriptRuns(said, dir, written, [...set, ...c.assigned]);
    if (run !== undefined && run.skips !== null) return `脚本 ${run.file} 第 ${run.line} 行：` + skipReason(run);
    if (run !== undefined) {
      return `脚本 ${run.file} 第 ${run.line} 行直接起了重活，不会进调度器（docs/agent/heavy-lease.md）：\n${run.text}\n` +
        `在脚本里把每条这样的命令写成 node "${RUNNER}" <原命令>，再重新运行脚本。`;
    }
  }
  return null;
}

function rewrite(payload, codex, command) {
  const input = payload.tool_input;
  // This is exclusively a PreToolUse input rewrite. Codex requires
  // the decision with updatedInput. Never answer PermissionRequest.
  if (codex) {
    if (payload.hook_event_name === 'PreToolUse' && payload.tool_name === 'Bash' &&
        Object.keys(input).length === 1 && singleInvocation(input.command)) {
      return { hookSpecificOutput: {
        hookEventName: 'PreToolUse', permissionDecision: 'allow', updatedInput: { command },
      } };
    }
    return { hookSpecificOutput: {
      hookEventName: 'PreToolUse', permissionDecision: 'deny',
      permissionDecisionReason: '重活需经调度器。请保留工作目录和原权限，重新提交下列命令：\n' + command,
    } };
  }
  return { hookSpecificOutput: { hookEventName: 'PreToolUse', updatedInput: { ...input, command } } };
}

/**
 * [answer] for Claude Code settings from before command_hook.mjs, which start this file as a hook next to the user's
 * copies of the other steps: a rewrite of theirs would race with this one, and heavy work could slip past the scheduler.
 * Such a call is refused with the finished command. Only settings that install_heavy_hooks.mjs --install has not been
 * over come here. Remove it, and the call without --codex, when no machine has them any more.
 */
export function answerBesideOldHooks(payload, options = {}) {
  const spelled = staticPathToolInput(payload, options.env);
  const sliced = slicedToolInput(payload);
  const out = answer(spelled === null ? payload : { ...payload, tool_input: spelled }, options);
  const command = out?.hookSpecificOutput.updatedInput?.command;
  // The rewriter of before also took assignments that static_path.mjs leaves alone (`PATH=/x; ...`).
  const assigns = payload?.tool_name === 'Bash' && /^\s*(?:cd\s[^;&|]*(?:&&|;)\s*)?[A-Za-z_]\w*=[^;&|]*(?:&&|;)/.test(payload.tool_input?.command);
  if (command === undefined || (spelled === null && sliced === null && !assigns)) return out;
  const refusal = refuse('本机重活要进调度器（docs/agent/heavy-lease.md）。这台机器还是旧的钩子设置，几份改写会互相覆盖，所以没有替你改。' +
    `原样发这一条即可${sliced === null ? '' : `，timeout 不超过 ${SUBAGENT_FOREGROUND_TIMEOUT_MS}`}：\n${command}\n` +
    '要根治请告诉用户在长期保留的 Fushi 检出里跑一次：node tool/claude_hooks/install_heavy_hooks.mjs --install');
  // A project's question is asked once: it comes along.
  const { updatedInput, ...asked } = out.hookSpecificOutput;
  return { ...out, hookSpecificOutput: { ...asked, ...refusal.hookSpecificOutput } };
}

async function main() {
  let input = '';
  for await (const chunk of process.stdin) input += chunk;
  let payload;
  try {
    payload = JSON.parse(input);
  } catch {
    return; // Not ours to judge.
  }
  const options = { env: process.env, inspect: reviewProjects };
  const out = process.argv.includes('--codex')
    ? answer(payload, { ...options, codex: true }) : answerBesideOldHooks(payload, options);
  if (out !== null) process.stdout.write(JSON.stringify(out));
}

if (process.argv[1]?.endsWith('require_heavy_lease.mjs')) {
  await main();
}
