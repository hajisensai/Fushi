#!/usr/bin/env node
// Claude Code PreToolUse hook (Bash / PowerShell): refuses a bare local
// `flutter test|analyze|build`, `dart analyze` or `gradlew` that does not go through the
// machine-wide heavy-run lease (fushi/tool/heavy.dart), and tells the agent
// the wrapped form. Root CLAUDE.md "本机重活一律走租约" is the rule; this only
// gives it teeth. Enable in .claude/settings.json:
//
//   "hooks": { "PreToolUse": [ { "matcher": "Bash|PowerShell", "hooks": [
//     { "type": "command", "command": "node tool/claude_hooks/require_heavy_lease.mjs" } ] } ] }
//
// pre_push_check.dart / flutter_test_failures.dart take the lease themselves
// and are not matched; `FUSHI_HEAVY=off` in the command opts out explicitly.

import { commandWords, exeName, splitSegments } from './shell_segments.mjs';

export { splitSegments };

const HEAVY_FLUTTER_VERBS = new Set(['test', 'analyze', 'build']);
const HEAVY_DART_VERBS = new Set(['analyze']);

/** The first command segment that is a bare heavy run, or null. */
export function findBareHeavyCommand(command) {
  if (typeof command !== 'string' || command.length === 0) return null;
  // An explicit opt-out; a heavy.dart run is judged per segment below (its
  // command word is `dart` and its first argument the script, never a verb),
  // so a mention such as `grep heavy.dart x; flutter test` no longer hides
  // the bare run that follows it.
  if (/FUSHI_HEAVY\s*=\s*['"]?off/i.test(command)) return null;
  for (const raw of splitSegments(command)) {
    const tokens = commandWords(raw).map((w) => w.text);
    if (tokens.length === 0) continue;
    const exe = exeName(tokens[0]);
    const rest = tokens.slice(1);
    if (exe === 'gradlew' || exe === 'gradle') return raw.trim();
    const verb = rest.find((t) => !t.startsWith('-'))?.toLowerCase();
    if (!verb) continue;
    if (exe === 'flutter' && HEAVY_FLUTTER_VERBS.has(verb)) return raw.trim();
    // `dart analyze` starts the same analysis server as `flutter analyze`:
    // with path arguments it still builds every context those paths touch,
    // and on fushi/ that is 20-40 GB of commit each. Four of them left behind
    // by ended sessions took the machine to 191/192 GB commit (2026-11-29).
    if (exe === 'dart' && HEAVY_DART_VERBS.has(verb)) return raw.trim();
    // The two-step form of the same run; heavy.dart uses it by itself.
    if (exe === 'dart' && /(^|[\\/])tool[\\/]analyze\.dart$/.test(verb)) return raw.trim();
  }
  return null;
}

export function denial(segment) {
  return {
    hookSpecificOutput: {
      hookEventName: 'PreToolUse',
      permissionDecision: 'deny',
      permissionDecisionReason:
        `本机重活必须走租约（根 CLAUDE.md「本机重活一律走租约」）：\`${segment}\` ` +
        '请在 fushi/ 下改写成 `dart tool/heavy.dart -- <原命令>`（用 dart 直接跑，不加 run）。' +
        '它会排队等槽位与内存、低优先级运行、内存封顶，不会拖垮用户的电脑或与别的 agent 互抢 build/。' +
        '`dart tool/heavy.dart --status` 可看当前占用。',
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
  const segment = findBareHeavyCommand(payload?.tool_input?.command);
  if (segment) process.stdout.write(JSON.stringify(denial(segment)));
}

if (process.argv[1]?.endsWith('require_heavy_lease.mjs')) {
  await main();
}
