import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';

import { install, installPlan, withHeavyHook } from './install_heavy_hooks.mjs';

test('local installation preserves other hooks, matchers, permissions and trust', () => {
  const other = { type: 'command', command: 'other PreToolUse', timeout: 5 };
  const before = {
    permissions: { deny: ['Bash(example)'] },
    hooks: {
      PermissionRequest: [{ hooks: [other] }],
      PreToolUse: [
        { matcher: 'Bash', hooks: [other] },
        { matcher: 'Bash|PowerShell', hooks: [
          { type: 'command', command: 'node D:/old/tool/claude_hooks/require_heavy_lease.mjs' },
        ] },
        { matcher: 'Read', hooks: [{ type: 'command', command: 'audit --file require_heavy_lease.mjs' }] },
      ],
    },
  };
  for (const host of ['codex', 'claude']) {
    const next = withHeavyHook(before, host);
    assert.deepEqual(next.hooks.PermissionRequest, before.hooks.PermissionRequest);
    assert.deepEqual(next.permissions, before.permissions);
    assert.deepEqual(next.hooks.PreToolUse.slice(0, 2), [before.hooks.PreToolUse[0], before.hooks.PreToolUse[2]]);
    assert.equal(next.hooks.PreToolUse.length, 3);
    const entry = next.hooks.PreToolUse[2];
    assert.equal(entry.matcher, host === 'codex' ? '^Bash$' : 'Bash|PowerShell');
    assert.equal(entry.hooks[0].command.endsWith(' --codex'), host === 'codex');
    assert.equal(next.hooks.SessionStart, undefined);
    assert.deepEqual(withHeavyHook(next, host), next);
  }
});

test('custom config homes, repeated installation and concurrent edits', (t) => {
  const home = mkdtempSync(path.join(os.tmpdir(), 'agent hooks '));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const env = { CODEX_HOME: path.join(home, 'cx'), CLAUDE_CONFIG_DIR: path.join(home, 'cc') };
  const plan = () => installPlan(home, env);
  const [codex, claude] = plan();
  assert.equal(codex.file, path.join(env.CODEX_HOME, 'hooks.json'));
  assert.equal(claude.file, path.join(env.CLAUDE_CONFIG_DIR, 'settings.json'));
  install(codex);
  mkdirSync(env.CLAUDE_CONFIG_DIR);
  writeFileSync(claude.file, '{"edited":true}');
  assert.throws(() => install(claude), /changed during/);
  assert.equal(readFileSync(claude.file,'utf8'), '{"edited":true}');
  for (const item of plan()) install(item);
  assert.equal(JSON.parse(readFileSync(claude.file,'utf8')).edited, true);
  assert.ok(plan().every((item) => !item.changed));
  writeFileSync(claude.file, 'incomplete');
  assert.throws(plan);
});
