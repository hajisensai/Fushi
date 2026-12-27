#!/usr/bin/env node
// Claude Code PreToolUse hook (Bash / PowerShell): a heavy command typed as it is -- `flutter test`, `gradlew`,
// `cargo test`, ... -- goes through this machine's scheduler (fushi/tool/heavy.dart) without anybody having to
// remember the prefix. The hook puts `node <here>/heavy_exec.mjs` in front of it and changes nothing else: `cd`,
// environment prefixes, pipes, redirections, the other commands of the line. heavy_exec.mjs finds the checkout the
// command runs in, starts its heavy.dart with the same directory, environment and streams, and exits with its code;
// in a checkout or worktree of another repository registered there (heavy_guest.mjs) it starts the heavy.dart of the
// checkout this hook is in. In any other directory, and where the scheduler does not apply (CI, FUSHI_HEAVY=off, inside a scheduled run), it runs
// the command itself.
//
// What is heavy comes from heavy_commands.json, written by fushi/tool/gen_heavy_commands.dart from the one list in
// fushi/tool/test_flow/heavy_commands.dart. Enable in .claude/settings.json:
//
//   "hooks": { "PreToolUse": [ { "matcher": "Bash|PowerShell", "hooks": [
//     { "type": "command", "command": "node tool/claude_hooks/require_heavy_lease.mjs" } ] } ] }
//
// Hooks run in parallel, each on the original input, and only one `updatedInput` counts. When another installed one
// (subagent_wait_slice.mjs, bash_static_path_rewriter.py) changes the same command, which one wins is not defined;
// losing would let the bare command run. That case alone is refused, with the command to send instead. A subagent's
// wait limit is put on here, so the common case is not one.

import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { LIST, guestOperand, guestTarget, nativePath, shellOnly } from './heavy_guest.mjs';
import { commandWords, exeName, segmentSpans, splitSegments } from './shell_segments.mjs';
import { SUBAGENT_FOREGROUND_TIMEOUT_MS, SUBAGENT_HEAVY_WAIT_MAX_MIN, slicedToolInput } from './subagent_wait_slice.mjs';

export { splitSegments };

const RUNNER = fileURLToPath(new URL('./heavy_exec.mjs', import.meta.url)).replace(/\\/g, '/');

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

/** The heavy_commands.json entry the words run, or null. */
export function heavyEntry(words) {
  const exe = exeName(words[0]);
  const args = words.slice(1);
  const redirect = args.findIndex((a) => /^\d*[<>]/.test(a) || a === '&>');
  const own = redirect < 0 ? args : args.slice(0, redirect);
  if (own.some((a) => a === '--help' || a === '-h')) return null;
  const verb = own.find((a) => !a.startsWith('-') && !a.startsWith('+'))?.toLowerCase();
  for (const entry of LIST.commands) {
    if (!entry.exe.includes(exe)) continue;
    if (entry.firstArg !== null && own[0] !== entry.firstArg) continue;
    if (!runsVerb(entry, verb)) continue;
    return isTargeted(entry, verb, own) ? null : entry;
  }
  // A script: itself, or what a shell is given.
  const shell = ['bash', 'sh', 'powershell', 'pwsh'].includes(exe);
  let operand = words[0];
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
  for (const script of LIST.scripts) {
    // As much of the path as was typed (heavy_commands.dart heavyScriptAt): from inside native/<crate>/, the name.
    const want = script.path.split('/');
    const n = Math.min(parts.length, want.length);
    const pattern = want.slice(-n).map((p) => p.split('*').map(escapeRegExp).join('[^/]*')).join('/');
    if (n > 0 && new RegExp(`^${pattern}$`).test(parts.slice(-n).join('/'))) return script;
  }
  return null;
}

const escapeRegExp = (s) => s.replace(/[.+?^${}()|[\]\\]/g, '\\$&');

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
export function bareHeavyRuns(command, cwd = process.cwd()) {
  if (typeof command !== 'string' || command.length === 0) return [];
  // An explicit opt-out; a heavy.dart run is judged per segment (its command word is `dart` and its first argument
  // the script, never a verb), so a mention such as `grep heavy.dart x; flutter test` does not hide what follows it.
  if (/FUSHI_HEAVY\s*=\s*['"]?off/i.test(command)) return [];
  const found = [];
  let dir = cwd;
  for (const segment of segmentSpans(command)) {
    const words = commandWords(segment.text);
    if (words.length === 0) continue;
    const said = words.map((w) => bare(w.text));
    dir = dirAfter(said, dir);
    if (heavyEntry(said) === null && !isGuestRun(said, dir)) continue;
    found.push({ at: segment.start + words[0].start, text: segment.text });
  }
  return found;
}

/** The first command segment that is a bare heavy run, or null. */
export function findBareHeavyCommand(command, cwd) {
  return bareHeavyRuns(command, cwd)[0]?.text ?? null;
}

/** [command] with its bare heavy runs going through the scheduler, or null when it has none. */
export function rerouted(command, { waitMaxMin, runner = RUNNER, cwd } = {}) {
  const runs = bareHeavyRuns(command, cwd);
  if (runs.length === 0) return null;
  const wait = waitMaxMin === undefined ? '' : ` --wait-max-min=${waitMaxMin}`;
  let out = command;
  for (const { at } of runs.reverse()) out = `${out.slice(0, at)}node "${runner}"${wait} ${out.slice(at)}`;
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

/** The hook's answer to a PreToolUse payload, or null: the call stays as it is. */
export function answer(payload) {
  const input = payload?.tool_input;
  if (input === null || typeof input !== 'object') return null;
  if (payload.tool_name !== 'Bash' && payload.tool_name !== 'PowerShell') return null;
  const subagent = typeof payload.agent_id === 'string' && payload.agent_id.length > 0;
  const command = rerouted(input.command, {
    waitMaxMin: subagent ? SUBAGENT_HEAVY_WAIT_MAX_MIN : undefined,
    cwd: typeof payload.cwd === 'string' ? payload.cwd : undefined,
  });
  if (command === null) return null;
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
  const out = answer(payload);
  if (out !== null) process.stdout.write(JSON.stringify(out));
}

if (process.argv[1]?.endsWith('require_heavy_lease.mjs')) {
  await main();
}
