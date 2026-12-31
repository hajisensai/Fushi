import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';

import { FULL_HOLD_FLAG, HOLD_MS, STALL_ENV } from './subagent_hold_stop.mjs';
import {
  INSTALLED_FILES,
  SUBAGENT_FOREGROUND_TIMEOUT_MS,
  WAIT_REFUSED,
  install,
  slicedToolInput,
  withHeavyWaitLimit,
} from './subagent_wait_slice.mjs';

const sub = (toolInput, toolName = 'Bash') => ({
  agent_id: 'a1',
  agent_type: 'general',
  tool_name: toolName,
  tool_input: toolInput,
});

test('the cap stays under the 5-minute subagent cache TTL', () => {
  assert.ok(SUBAGENT_FOREGROUND_TIMEOUT_MS < 5 * 60 * 1000);
  assert.ok(SUBAGENT_FOREGROUND_TIMEOUT_MS >= 4 * 60 * 1000);
});

test('a long foreground wait inside a subagent is capped, other fields kept', () => {
  for (const tool of ['Bash', 'PowerShell']) {
    assert.deepEqual(
      slicedToolInput(sub({ command: 'x', description: 'd', timeout: 600000 }, tool)),
      { command: 'x', description: 'd', timeout: SUBAGENT_FOREGROUND_TIMEOUT_MS },
    );
  }
});

test('main conversation, background, short and default timeouts are left alone', () => {
  for (const payload of [
    { tool_name: 'Bash', tool_input: { command: 'x', timeout: 600000 } }, // main: no agent_id
    { agent_type: 'general', tool_name: 'Bash', tool_input: { command: 'x', timeout: 600000 } },
    { agent_id: '', tool_name: 'Bash', tool_input: { command: 'x', timeout: 600000 } },
    sub({ command: 'x', timeout: 600000, run_in_background: true }),
    sub({ command: 'x', timeout: SUBAGENT_FOREGROUND_TIMEOUT_MS }),
    sub({ command: 'x', timeout: 120000 }),
    sub({ command: 'x' }),
    sub({ command: 'x', timeout: '600000' }),
    sub({ file_path: 'a', timeout: 600000 }, 'Read'),
    sub(null),
    null,
    'not an object',
  ]) {
    assert.equal(slicedToolInput(payload), null, JSON.stringify(payload));
  }
});

test('a subagent heavy.dart run gets the wait limit, background ones too', () => {
  const cmd = 'cd fushi && dart tool/heavy.dart -- flutter test a_test.dart --no-pub > x.log 2>&1';
  const want = 'cd fushi && dart tool/heavy.dart --wait-max-min=10 -- flutter test a_test.dart --no-pub > x.log 2>&1';
  assert.deepEqual(slicedToolInput(sub({ command: cmd, timeout: 270000 })), { command: want, timeout: 270000 });
  assert.deepEqual(slicedToolInput(sub({ command: cmd, run_in_background: true })), {
    command: want,
    run_in_background: true,
  });
  assert.deepEqual(slicedToolInput(sub({ command: cmd, timeout: 600000 }, 'PowerShell')), {
    command: want,
    timeout: SUBAGENT_FOREGROUND_TIMEOUT_MS,
  });
  // Main conversation: no limit.
  assert.equal(slicedToolInput({ tool_name: 'Bash', tool_input: { command: cmd } }), null);
});

test('withHeavyWaitLimit leaves set limits, reports and other commands alone', () => {
  for (const c of [
    'dart tool/heavy.dart --wait-max-min=3 -- flutter analyze',
    'dart tool/heavy.dart --status',
    'dart tool/heavy.dart --stats=3',
    'dart tool/heavy.dart --replay',
    'flutter test a_test.dart',
    'cat tool/heavy.dart.bak x',
    'grep -n heavy.dart docs/agent/heavy-lease.md',
    'git diff origin/develop -- fushi/tool/heavy.dart fushi/tool/test_flow',
    'cat fushi/tool/heavy.dart | head',
    // A .dart file followed by heavy.dart is an argument list, not a run
    // (2026-11-30: the old whole-line regex rewrote these).
    'wc -l tool/sched/a.dart tool/heavy.dart tool/dist_test.dart',
    'wc -l a.dart heavy.dart',
    "sed -n '1,40p' tool/x.dart tool/heavy.dart",
    'git diff -- fushi/tool/a.dart fushi/tool/heavy.dart b',
    "cat > x.py <<'EOF'\nrun('dart tool/heavy.dart -- flutter test a.dart')\nEOF\npython -I x.py",
    'grep -n "dart tool/heavy.dart -- flutter" docs/agent/heavy-lease.md',
    'echo dart tool/heavy.dart -- flutter test',
    'dart format tool/heavy.dart tool/dist_test.dart',
  ]) {
    assert.equal(withHeavyWaitLimit(c), null, c);
  }
  assert.equal(
    withHeavyWaitLimit('dart ../tool/heavy.dart --check-only -- .\\gradlew.bat x'),
    'dart ../tool/heavy.dart --wait-max-min=10 --check-only -- .\\gradlew.bat x',
  );
  assert.equal(
    withHeavyWaitLimit('cd fushi; dart run tool/heavy.dart -- flutter test a.dart'),
    'cd fushi; dart run tool/heavy.dart --wait-max-min=10 -- flutter test a.dart',
  );
  assert.equal(
    withHeavyWaitLimit("cat > x <<'EOF'\ndart tool/heavy.dart -- a\nEOF\ndart tool/heavy.dart -- flutter analyze"),
    "cat > x <<'EOF'\ndart tool/heavy.dart -- a\nEOF\ndart tool/heavy.dart --wait-max-min=10 -- flutter analyze",
  );
  assert.equal(
    withHeavyWaitLimit('& "D:/flutter/bin/dart.bat" "tool/heavy.dart" -- flutter analyze 2>&1 | tail'),
    '& "D:/flutter/bin/dart.bat" "tool/heavy.dart" --wait-max-min=10 -- flutter analyze 2>&1 | tail',
  );
  assert.equal(
    withHeavyWaitLimit('dart.exe D:/r/fushi/tool/heavy.dart -- flutter analyze'),
    'dart.exe D:/r/fushi/tool/heavy.dart --wait-max-min=10 -- flutter analyze',
  );
});

test('withHeavyWaitLimit reaches a run behind a wrapper, in the text of another shell and on a joined line', () => {
  const run = 'dart tool/heavy.dart -- flutter test';
  const limited = 'dart tool/heavy.dart --wait-max-min=10 -- flutter test';
  for (const around of ['timeout --signal KILL 60 @', '/usr/bin/env A=1 @', 'nice -n 5 @ | tail', "bash -c 'cd x && @'", 'bash <<EOF\n@\nEOF', 'out=$(@ 2>&1)', 'case x in a) @;; esac']) {
    assert.equal(withHeavyWaitLimit(around.replace('@', run)), around.replace('@', limited));
  }
  assert.equal(withHeavyWaitLimit('dart \\\n  tool/heavy.dart -- a'), 'dart \\\n  tool/heavy.dart --wait-max-min=10 -- a');
});

test('withHeavyWaitLimit judges each heavy.dart run of a chain by its own flags', () => {
  // HBK-AUDIT-234: a limit on the first run used to exempt the whole chain.
  assert.equal(
    withHeavyWaitLimit(
      'dart tool/heavy.dart --wait-max-min=3 -- flutter analyze; dart tool/heavy.dart -- flutter test a.dart',
    ),
    'dart tool/heavy.dart --wait-max-min=3 -- flutter analyze; dart tool/heavy.dart --wait-max-min=10 -- flutter test a.dart',
  );
  assert.equal(
    withHeavyWaitLimit(
      'dart tool/heavy.dart -- flutter analyze && dart tool/heavy.dart --wait-max-min=0 -- flutter test',
    ),
    'dart tool/heavy.dart --wait-max-min=10 -- flutter analyze && dart tool/heavy.dart --wait-max-min=0 -- flutter test',
  );
  // A `--wait-max-min` after `--` belongs to the wrapped command, not heavy.dart.
  assert.equal(
    withHeavyWaitLimit('dart tool/heavy.dart -- tool --wait-max-min=3'),
    'dart tool/heavy.dart --wait-max-min=10 -- tool --wait-max-min=3',
  );
  assert.equal(
    withHeavyWaitLimit(
      'dart tool/heavy.dart --wait-max-min=1 -- a; dart tool/heavy.dart --check-only --wait-max-min=2 -- b',
    ),
    null,
  );
});

test('the hook answers updatedInput JSON on stdin input, nothing otherwise', () => {
  const script = fileURLToPath(new URL('./subagent_wait_slice.mjs', import.meta.url));
  const run = (stdin) => spawnSync(process.execPath, [script], { input: stdin, encoding: 'utf8' });

  const capped = run(JSON.stringify(sub({ command: 'make all', timeout: 600000 })));
  assert.equal(capped.status, 0);
  assert.deepEqual(JSON.parse(capped.stdout).hookSpecificOutput, {
    hookEventName: 'PreToolUse',
    updatedInput: { command: 'make all', timeout: SUBAGENT_FOREGROUND_TIMEOUT_MS },
  });

  const poll = { command: 'until x; do sleep 20; done', timeout: 600000 };
  const refused = JSON.parse(run(JSON.stringify(sub(poll))).stdout).hookSpecificOutput;
  assert.deepEqual(refused, {
    hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: WAIT_REFUSED,
  });

  for (const stdin of [
    JSON.stringify({ tool_name: 'Bash', tool_input: poll }), // the main conversation may
    JSON.stringify(sub({ ...poll, run_in_background: true })),
    JSON.stringify({ tool_name: 'Bash', tool_input: { command: 'x', timeout: 600000 } }),
    'not json',
    '',
  ]) {
    const quiet = run(stdin);
    assert.equal(quiet.status, 0);
    assert.equal(quiet.stdout, '');
  }
});

test('--install copies the hook, registers it once and keeps the old settings', () => {
  const home = mkdtempSync(path.join(os.tmpdir(), 'wait-slice-'));
  try {
    const claudeDir = path.join(home, '.claude');
    mkdirSync(claudeDir);
    const settingsPath = path.join(claudeDir, 'settings.json');
    const before = '﻿{"env":{"A":"中文"},"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[]}]}}';
    writeFileSync(settingsPath, before);

    install(home);
    const target = path.join(claudeDir, 'hooks', 'subagent_wait_slice.mjs');
    assert.ok(existsSync(target));
    assert.equal(readFileSync(`${settingsPath}.bak-subagent-wait-slice`, 'utf8'), before);
    const settings = JSON.parse(readFileSync(settingsPath, 'utf8'));
    assert.equal(settings.env.A, '中文');
    assert.equal(settings.env.CLAUDE_CODE_STOP_HOOK_BLOCK_CAP, '1000');
    assert.equal(settings.hooks.PreToolUse.length, 2);
    const entry = settings.hooks.PreToolUse[1];
    assert.equal(entry.matcher, 'Bash|PowerShell');
    assert.equal(entry.hooks[0].command, `node "${target.replace(/\\/g, '/')}"`);

    const stop = settings.hooks.SubagentStop[0].hooks[0];
    assert.ok(stop.command.endsWith(`/hooks/subagent_hold_stop.mjs" ${FULL_HOLD_FLAG}`));
    // The wait ends before the hook's own timeout, and that before the agent counts as stalled.
    assert.ok(HOLD_MS < stop.timeout * 1000 && stop.timeout * 1000 < Number(settings.env[STALL_ENV]));
    for (const name of INSTALLED_FILES) assert.ok(existsSync(path.join(claudeDir, 'hooks', name)), name);

    // The installed copy answers like the original, and a second run adds nothing.
    const out = spawnSync(process.execPath, [target], {
      input: JSON.stringify(sub({ command: 'x', timeout: 600000 })),
      encoding: 'utf8',
    });
    assert.equal(JSON.parse(out.stdout).hookSpecificOutput.updatedInput.timeout, SUBAGENT_FOREGROUND_TIMEOUT_MS);
    assert.ok(install(home).includes('already registered in settings.json'));
    assert.equal(JSON.parse(readFileSync(settingsPath, 'utf8')).hooks.PreToolUse.length, 2);

    // An older registration is brought up to date in place; a larger limit of the user's stays.
    const older = structuredClone(settings);
    older.hooks.SubagentStop[0].hooks[0] = { type: 'command', command: 'node C:/x/subagent_hold_stop.mjs', timeout: 330, statusMessage: 's' };
    delete older.env[STALL_ENV];
    older.env.CLAUDE_CODE_STOP_HOOK_BLOCK_CAP = '5000';
    writeFileSync(settingsPath, JSON.stringify(older));
    install(home);
    const updated = JSON.parse(readFileSync(settingsPath, 'utf8'));
    assert.deepEqual(updated.hooks.SubagentStop, [{ hooks: [{ ...stop, statusMessage: 's' }] }]);
    assert.deepEqual(updated.env, { ...settings.env, CLAUDE_CODE_STOP_HOOK_BLOCK_CAP: '5000' });

    // No settings file yet: one is created.
    const fresh = mkdtempSync(path.join(os.tmpdir(), 'wait-slice-'));
    try {
      install(fresh);
      const created = JSON.parse(readFileSync(path.join(fresh, '.claude', 'settings.json'), 'utf8'));
      assert.equal(created.hooks.PreToolUse.length, 1);
    } finally {
      rmSync(fresh, { recursive: true, force: true });
    }
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
});
