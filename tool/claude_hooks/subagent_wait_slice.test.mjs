import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';

import { refusesWait, slicedToolInput, SUBAGENT_FOREGROUND_TIMEOUT_MS } from './subagent_wait_slice.mjs';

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

test('a subagent heavy.dart run stays in the queue: only the timeout is cut (BUG-6994)', () => {
  const command = 'cd fushi && dart tool/heavy.dart -- flutter test a_test.dart --no-pub > x.log 2>&1';
  assert.equal(slicedToolInput(sub({ command, timeout: 270000 })), null);
  assert.equal(slicedToolInput(sub({ command, run_in_background: true })), null);
  assert.deepEqual(slicedToolInput(sub({ command, timeout: 600000 }, 'PowerShell')), {
    command,
    timeout: SUBAGENT_FOREGROUND_TIMEOUT_MS,
  });
});

test('only a subagent\'s foreground wait is refused', () => {
  const poll = { command: 'until x; do sleep 20; done', timeout: 600000 };
  assert.equal(refusesWait(sub(poll)), true);
  assert.equal(refusesWait({ tool_name: 'Bash', tool_input: poll }), false, 'the main conversation may');
  assert.equal(refusesWait(sub({ ...poll, run_in_background: true })), false);
  assert.equal(refusesWait(sub({ command: 'make all', timeout: 600000 })), false);
});

test('its installer of before says where it went', () => {
  const script = fileURLToPath(new URL('./subagent_wait_slice.mjs', import.meta.url));
  const out = spawnSync(process.execPath, [script, '--install'], { encoding: 'utf8' });
  assert.equal(out.status, 64);
  assert.match(out.stderr, /install_heavy_hooks\.mjs --install/);
});
