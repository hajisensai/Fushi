import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

import { answer, SUBAGENT_WAIT_FLAG } from './command_hook.mjs';
import { SUBAGENT_FOREGROUND_TIMEOUT_MS, WAIT_REFUSED } from './subagent_wait_slice.mjs';

const main = (tool_input, tool_name = 'Bash') => ({ hook_event_name: 'PreToolUse', tool_name, cwd: 'D:\\x', tool_input });
const sub = (tool_input, tool_name) => ({ ...main(tool_input, tool_name), agent_id: 'a1' });
const says = (payload, options) => answer(payload, { subagentWait: true, ...options })?.hookSpecificOutput;
const EXEC = /node "[^"]*\/tool\/claude_hooks\/heavy_exec\.mjs"/g;

test('a heavy command that every step changes is right at once, with one answer', () => {
  for (const [payload, command, timeout] of [
    [main({ command: 'cd /d/x && flutter test a_test.dart' }), 'R flutter test a_test.dart'],
    [main({ command: 'S=/t/a; flutter test a_test.dart > $S/log 2>&1; tail $S/log' }), 'R flutter test a_test.dart > /t/a/log 2>&1; tail /t/a/log'],
    [main({ command: 'cd D:/x; S=/t/a; cd fushi && dart test a_test.dart > $S/log' }), 'cd fushi && R dart test a_test.dart > /t/a/log'],
    [sub({ command: 'flutter test a_test.dart', timeout: 600000 }), 'R flutter test a_test.dart', SUBAGENT_FOREGROUND_TIMEOUT_MS],
    [sub({ command: 'flutter analyze', timeout: 600000 }, 'PowerShell'), 'R flutter analyze', SUBAGENT_FOREGROUND_TIMEOUT_MS],
    [sub({ command: 'cd "D:/x" && S=/t/a; cargo build > ${S}/log', timeout: 600000 }), 'R cargo build > /t/a/log', SUBAGENT_FOREGROUND_TIMEOUT_MS],
    [sub({ command: 'cd /d/x && flutter build apk', timeout: 600000, run_in_background: true }), 'R flutter build apk', 600000],
  ]) {
    payload.tool_input.description = 'd';
    const out = says(payload);
    const { command: got, ...rest } = out.updatedInput;
    assert.equal(out.permissionDecision, undefined, payload.tool_input.command);
    assert.equal(got.replace(EXEC, 'R'), command);
    assert.deepEqual(rest, {
      ...(timeout && { timeout }), description: 'd', ...(payload.tool_input.run_in_background && { run_in_background: true }),
    });
    assert.equal(says({ ...payload, tool_input: out.updatedInput }), undefined, 'nothing left to change');
  }
});

test('a step alone still answers, and what none of them touches stays', () => {
  assert.deepEqual(says(main({ command: 'cd /d/x && git status', timeout: 600000 })), {
    hookEventName: 'PreToolUse', updatedInput: { command: 'git status', timeout: 600000 },
  });
  assert.deepEqual(says(sub({ command: 'git status', timeout: 600000 })).updatedInput, {
    command: 'git status', timeout: SUBAGENT_FOREGROUND_TIMEOUT_MS,
  });
  for (const payload of [
    main({ command: 'git status' }), main({ command: 'cd /d/x && ls' }, 'PowerShell'), sub({ command: 'dart tool/heavy.dart -- flutter test' }),
    main({ command: 'cd /d/x && ls' }, 'Read'), main(null), main({}), { ...main({ command: 'dart test' }), hook_event_name: 'PermissionRequest' }, null,
  ]) assert.equal(says(payload), undefined, JSON.stringify(payload));
});

test('any step refuses for all', () => {
  const poll = { command: 'cd /d/x && until grep -q ok a.log; do sleep 20; done', timeout: 600000 };
  assert.deepEqual(says(sub(poll)), { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: WAIT_REFUSED });
  const off = says(sub({ command: 'cd /d/x && FUSHI_HEAVY=off dart test', timeout: 600000 }));
  assert.equal(off.permissionDecision, 'deny');
  assert.equal(off.updatedInput, undefined);
  assert.equal(says(main({ command: 'cd /d/x && export FUSHI_HEAVY=off; dart test' })).permissionDecision, 'deny');
  // Only where subagent_hold_stop.mjs does the waiting: a cloud session has not got it.
  assert.deepEqual(says(sub(poll), { subagentWait: false }).updatedInput, { ...poll, command: 'until grep -q ok a.log; do sleep 20; done' });
  assert.equal(says(sub({ command: 'git status', timeout: 600000 }), { subagentWait: false }), undefined);
});

test('where nothing is scheduled the other steps still work', () => {
  for (const env of [{ CI: 'true' }, { FUSHI_HEAVY: 'off' }, { FUSHI_HEAVY_LEASE: '1' }]) {
    assert.deepEqual(says(sub({ command: 'cd /d/x && dart test', timeout: 600000 }), { env }).updatedInput, {
      command: 'dart test', timeout: SUBAGENT_FOREGROUND_TIMEOUT_MS,
    });
  }
});

test('as a process: one JSON answer, Chinese and backslashes intact, silence otherwise', () => {
  const script = fileURLToPath(new URL('./command_hook.mjs', import.meta.url));
  const env = Object.fromEntries(Object.entries(process.env)
    .filter(([k]) => !/^(CI|FUSHI_HEAVY|FUSHI_HEAVY_LEASE|DIST_CHECKOUT)$/i.test(k)));
  const run = (input, flags = [SUBAGENT_WAIT_FLAG]) => {
    const out = spawnSync(process.execPath, [script, ...flags], { input, env, encoding: 'utf8' });
    assert.equal(out.status, 0, out.stderr);
    return out.stdout;
  };
  const payload = sub({ command: "cd /d/x && flutter test a_test.dart --name '中文\\d'", timeout: 600000, description: '跑测试' });
  const { updatedInput } = JSON.parse(run(JSON.stringify(payload))).hookSpecificOutput;
  assert.equal(updatedInput.command.replace(EXEC, 'R'), "R flutter test a_test.dart --name '中文\\d'");
  assert.equal(updatedInput.description, '跑测试');
  assert.equal(updatedInput.timeout, SUBAGENT_FOREGROUND_TIMEOUT_MS);
  assert.equal(JSON.parse(run(JSON.stringify(payload), [])).hookSpecificOutput.updatedInput.timeout, 600000);
  for (const quiet of [JSON.stringify(main({ command: 'git status' })), 'not json', '']) assert.equal(run(quiet), '');
});
