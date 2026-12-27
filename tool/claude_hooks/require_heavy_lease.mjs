#!/usr/bin/env node
// PreToolUse for Claude Code (Bash / PowerShell) and Codex (--codex).
// Both inspect the same command registry and use the same runner. Codex
// rewrites only a single, literal shell invocation. Compound commands go
// back to the agent, as do Claude commands changed by another hook.
// See docs/agent/heavy-lease.md for installation and scope.

import { existsSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { applySessionEnvironment } from '../cloud_session/environment.mjs';
import { LIST, guestOperand, guestTarget, nativePath, rootOf, shellOnly } from './heavy_guest.mjs';
import { projectCommand, reviewProjects, withProjectNotices } from './heavy_projects.mjs';
import { commandWords, exeName, segmentSpans, splitSegments } from './shell_segments.mjs';
import { SUBAGENT_FOREGROUND_TIMEOUT_MS, SUBAGENT_HEAVY_WAIT_MAX_MIN, slicedToolInput } from './subagent_wait_slice.mjs';

export { splitSegments };

const RUNNER_PATH = fileURLToPath(new URL('./heavy_exec.mjs', import.meta.url));
const RUNNER = RUNNER_PATH.replace(/\\/g, '/');

const bare = (word) => word.replace(/^['"]|['"]$/g, '').replace(/\)+$/, '');

/** One step of an edit loop, by the entry's own words: left alone. */
function isTargeted(entry, verb, args) {
  if (args.some((a) => entry.targetedOptions.includes(a.split('=')[0]))) return true;
  const release = args.some((a, i) =>
    entry.releaseOptions.includes(a) || (a === '--profile' && args[i + 1] === 'release'));
  if (release) return false;
  if (entry.devVerbs.includes(verb)) return true;
  if (!entry.targetedVerbs.includes(verb)) return false;
  let seenVerb = false;
  for (let i = 0; i < args.length; i += 1) {
    if (args[i].startsWith('-')) {
      if (entry.valueOptions.includes(args[i])) i += 1;
    } else if (seenVerb) {
      return true;
    } else {
      seenVerb = true;
    }
  }
  return false;
}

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
  const verb = own.find((a) => !a.startsWith('-') && !a.startsWith('+'))?.toLowerCase();
  for (const entry of LIST.commands) {
    if (!entry.exe.includes(exe)) continue;
    if (entry.firstArg !== null && own[0] !== entry.firstArg) continue;
    if (!runsVerb(entry, verb)) continue;
    if (!finiteWork(exe, own)) return null;
    return isTargeted(entry, verb, own) ? null : entry;
  }
  return scriptEntry(words[0], own, LIST.scripts);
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
    while (i < words.length && (/^-/.test(words[i]) || (exe === 'cmd' && /^\/[dcs]$/i.test(words[i])))) {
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
  if (exeName(words[0]) === 'dart') {
    const script = words[words[1] === 'run' ? 2 : 1];
    return !!script && LIST.clients.includes(path.posix.basename(script.replaceAll('\\', '/'))) &&
      (script.endsWith('heavy.dart') ? words.includes('--') : !words.includes('--help'));
  }
  return scriptEntry(words[0], words.slice(1), LIST.self) !== null;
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

/** The spans in [command], started in [cwd], of the command words of its bare heavy runs. */
export function bareHeavyRuns(command, cwd = process.cwd(), session = false, powershell = false) {
  if (typeof command !== 'string' || command.length === 0) return [];
  const found = [];
  let dir = cwd;
  let disabled = false;
  for (const segment of segmentSpans(command)) {
    // Only an actual assignment applies. A quoted example or an opt-out
    // on one shell command cannot exempt a later command.
    const setting = /^(?:export\s+|\$env:)FUSHI_HEAVY\s*=\s*['"]?(\w*)['"]?\s*$/i.exec(segment.text);
    if (setting) disabled = setting[1].toLowerCase() === 'off';
    if (/^unset\s+FUSHI_HEAVY$/i.test(segment.text)) disabled = false;
    const words = commandWords(segment.text, { keepFvm: true });
    if (words.length === 0) continue;
    if (powershell && /^["']/.test(words[0].text) && !/^&\s*/.test(segment.text)) continue;
    const said = words.map((w) => bare(w.text));
    dir = dirAfter(said, dir);
    const prefix = segment.text.slice(0, words[0].start);
    if (disabled || /(?:^|\s)FUSHI_HEAVY=['"]?off['"]?\s/i.test(prefix)) continue;
    const tool = exeName(said[0]) === 'fvm' ? said.slice(1) : said;
    if (!tool.length) continue;
    const envOnly = session && sessionClient(tool);
    if (!envOnly && heavyEntry(tool) === null && !workspaceRun(tool) &&
        !workspaceScript(tool, dir) && !externalCargo(tool, dir) && !externalCTest(tool, dir) && !isGuestRun(tool, dir)) continue;
    const literal = !prefix.trim() && tool === said;
    found.push({ at: segment.start + words[0].start, text: segment.text, envOnly, dir, words: tool, literal });
  }
  return found;
}

/** The first command segment that is a bare heavy run, or null. */
export function findBareHeavyCommand(command, cwd) {
  return bareHeavyRuns(command, cwd)[0]?.text ?? null;
}

/** [command] with its bare heavy runs going through the scheduler, or null when it has none. */
export function rerouted(command, { waitMaxMin, runner = RUNNER, cwd, session = false, powershell = false } = {}) {
  return wrapRuns(command, bareHeavyRuns(command, cwd, session, powershell), runner, waitMaxMin);
}

function wrapRuns(command, runs, runner, waitMaxMin, local) {
  if (runs.length === 0) return null;
  const wait = waitMaxMin === undefined ? '' : ` --wait-max-min=${waitMaxMin}`;
  let out = command;
  for (let i = runs.length - 1; i >= 0; i--) {
    const { at, envOnly } = runs[i];
    const pin = local?.has(i) ? ' --project-local' : '';
    out = `${out.slice(0, at)}node "${runner}"${envOnly ? ' --session-env' : wait + pin} ${out.slice(at)}`;
  }
  return out;
}

/** bash_static_path_rewriter.py may change it: a leading `cd` to where the session is, a leading assignment. */
function anotherHookMayRewrite(payload) {
  if (slicedToolInput(payload) !== null) return true;
  if (payload.tool_name !== 'Bash') return false;
  const command = payload.tool_input.command;
  if (/^\s*[A-Za-z_]\w*=(?:"[^"$`\\]*"|'[^']*'|[^\s;&|"'$`\\]+)\s*(?:&&|;)/.test(command)) return true;
  const cd = /^\s*cd\s+(?:"([^"]+)"|'([^']+)'|([^\s;&|"']+))\s*(?:&&|;)/.exec(command);
  if (cd === null || typeof payload.cwd !== 'string') return false;
  const norm = (p) =>
    p.trim().replace(/\\/g, '/').replace(/^\/([a-zA-Z])(?=\/|$)/, '$1:').replace(/\/+$/, '').toLowerCase();
  return norm(cd[1] ?? cd[2] ?? cd[3]) === norm(payload.cwd);
}

/** Only a direct, literal invocation is eligible for a Codex rewrite.
 * A shell prefix, expansion, operator, second command or redirection must
 * go back through a fresh tool call. A match inside quotes is not proof. */
export function singleInvocation(command) {
  if (!command || /[\r\n\u0000-\u001f|&;<>$`%!#(){}^]/.test(command)) return false;
  // One bare or quoted literal per argument. A quote escaped by Bash or
  // PowerShell, a glob or a command substitution is never transparent.
  const simple = /^(?:[\p{L}\p{N}_./:\\=+,@-]+|"[\p{L}\p{N} _./:\\=+,@-]+"|'[\p{L}\p{N} _./:\\=+,@-]+')$/u;
  const words = commandWords(command, { keepFvm: true });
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
  if (!runs.length) return null;
  const review = inspect?.(runs, effective);
  const command = wrapRuns(input.command, runs, RUNNER,
    subagent ? SUBAGENT_HEAVY_WAIT_MAX_MIN : undefined, review?.local);
  return withProjectNotices(rewrite(payload, codex, subagent, command), review?.notices, RUNNER, subagent);
}

function rewrite(payload, codex, subagent, command) {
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
  if (!anotherHookMayRewrite(payload)) {
    return { hookSpecificOutput: { hookEventName: 'PreToolUse', updatedInput: { ...input, command } } };
  }
  const cap = subagent && input.timeout > SUBAGENT_FOREGROUND_TIMEOUT_MS
    ? `，timeout 不超过 ${SUBAGENT_FOREGROUND_TIMEOUT_MS}` : '';
  return {
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: 'deny',
      permissionDecisionReason:
        '本机重活要进调度器（docs/agent/heavy-lease.md）。这条命令另一个 hook 也会改写，两份改写只有一份生效，' +
        `所以没有替你改。原样发这一条即可${cap}：\n${command}`,
    },
  };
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
  const out = answer(payload, { codex: process.argv.includes('--codex'), env: process.env, inspect: reviewProjects });
  if (out !== null) process.stdout.write(JSON.stringify(out));
}

if (process.argv[1]?.endsWith('require_heavy_lease.mjs')) {
  await main();
}
