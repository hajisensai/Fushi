import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';

import { mainCheckout } from './heavy_guest.mjs';
import { hookScript, runsOneOf } from './hook_settings.mjs';
import { install, installPlan, withHeavyHook, withLocalHooks } from './install_heavy_hooks.mjs';
import { FULL_HOLD_FLAG, HOLD_MS, LIMITS_BACKUP, STALL_ENV } from './subagent_hold_stop.mjs';

const command = (text, more = {}) => ({ type: 'command', command: text, ...more });
const here = path.dirname(fileURLToPath(import.meta.url));

/** The shape of the maintainer's settings of 2027-01-02: three hooks that rewrite, three of ours run from copies. */
const before2027 = (hooks) => ({
  env: { CLAUDE_CODE_STOP_HOOK_BLOCK_CAP: '5000', [STALL_ENV]: '3900000', A: '中文' },
  permissions: { deny: ['Bash(example)'] },
  hooks: {
    PostToolUse: [
      { matcher: 'Bash|PowerShell', hooks: [command(`python -I ${hooks}/auto_push_after_commit.py`)] },
      { matcher: 'Bash|PowerShell', hooks: [command(`node "${hooks}/ci_red_watch.mjs"`, { asyncRewake: true, timeout: 21600 })] },
    ],
    PreToolUse: [
      { matcher: 'Agent|Task', hooks: [command(`python -I ${hooks}/subagent_model_router.py`)] },
      { matcher: 'Bash', hooks: [command(`python -I ${hooks}/bash_static_path_rewriter.py`, { timeout: 10 })] },
      { matcher: 'Bash|PowerShell', hooks: [command(`node "${hooks}/subagent_wait_slice.mjs"`, { timeout: 10 })] },
      { matcher: 'Bash', hooks: [command(`node ${hooks}/deny_broad_search.mjs`, { timeout: 10 })] },
      { matcher: 'Bash|PowerShell', hooks: [command('node "D:/fushi/tool/claude_hooks/require_heavy_lease.mjs"', { timeout: 10 })] },
    ],
    SubagentStop: [{ hooks: [command(`node "${hooks}/subagent_hold_stop.mjs" ${FULL_HOLD_FLAG}`, { statusMessage: 's', timeout: 3660 })] }],
  },
});

test('local installation preserves other hooks, matchers, permissions and trust', () => {
  const other = command('other PreToolUse', { timeout: 5 });
  const before = {
    permissions: { deny: ['Bash(example)'] },
    hooks: {
      PermissionRequest: [{ hooks: [other] }],
      PreToolUse: [
        { matcher: 'Bash', hooks: [other] },
        { matcher: 'Bash|PowerShell', hooks: [command('node D:/old/tool/claude_hooks/require_heavy_lease.mjs')] },
        { matcher: 'Read', hooks: [command('audit --file require_heavy_lease.mjs')] },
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
    // Codex trusts a hook by its command: that one never changes.
    assert.match(entry.hooks[0].command, host === 'codex'
      ? /\/tool\/claude_hooks\/require_heavy_lease\.mjs" --codex$/ : /\/tool\/claude_hooks\/command_hook\.mjs"$/);
    assert.ok(existsSync(hookScript(entry.hooks[0].command)));
    assert.equal(next.hooks.SessionStart, undefined);
    assert.deepEqual(withHeavyHook(next, host), next);
    // Another hook behind it does not make it out of date.
    next.hooks.PreToolUse.push({ matcher: 'Bash', hooks: [other] });
    assert.deepEqual(withHeavyHook(next, host), next);
  }
  assert.throws(() => withHeavyHook({}, 'claude', '/a$b'), /literal/);
});

test('the hooks of before go in the same write, and only those', () => {
  const was = before2027('C:/Users/x/.claude/hooks');
  const next = withLocalHooks(was, 'D:/fushi/tool/claude_hooks');
  const [push, red] = was.hooks.PostToolUse;
  assert.deepEqual(next, {
    ...was,
    hooks: {
      PostToolUse: [push, { ...red, hooks: [{ ...red.hooks[0], command: 'node "D:/fushi/tool/claude_hooks/ci_red_watch.mjs"' }] }],
      PreToolUse: [was.hooks.PreToolUse[0], was.hooks.PreToolUse[3], { matcher: 'Bash|PowerShell', hooks: [
        command('node "D:/fushi/tool/claude_hooks/command_hook.mjs" --subagent-wait', { timeout: 10 })] }],
      SubagentStop: [{ hooks: [command(`node "D:/fushi/tool/claude_hooks/subagent_hold_stop.mjs" ${FULL_HOLD_FLAG}`,
        { statusMessage: 's', timeout: 3660 })] }],
    },
  });
  assert.deepEqual(withLocalHooks(next, 'D:/fushi/tool/claude_hooks'), next);
  // Back next to the new one (an old installer run once more): out of date again.
  next.hooks.PreToolUse.unshift(was.hooks.PreToolUse[2]);
  assert.equal(withLocalHooks(next, 'D:/fushi/tool/claude_hooks').hooks.PreToolUse.length, 3);
});

test('a hook is ours by what it runs, not by what it mentions', () => {
  const file = ['subagent_wait_slice.mjs'];
  for (const yes of ['node "C:/a b/.claude/hooks/subagent_wait_slice.mjs"', 'node C:\\a\\hooks\\subagent_wait_slice.mjs --x',
    'python -I /r/tool/claude_hooks/subagent_wait_slice.mjs', '/usr/bin/node /r/tool/claude_hooks/subagent_wait_slice.mjs']) {
    assert.equal(runsOneOf(command(yes), file), true, yes);
  }
  for (const no of ['audit --file /hooks/subagent_wait_slice.mjs', 'node /mine/subagent_wait_slice.mjs', 'node /x/claude_hooks/subagent_wait_slice.mjs',
    'node /a/hooks/other.mjs /b/hooks/subagent_wait_slice.mjs', 'node /hooks/subagent_wait_slice.mjs; other']) {
    assert.equal(runsOneOf(command(no), file), false, no);
  }
  assert.equal(runsOneOf({ type: 'prompt', prompt: 'x' }, file), false);
});

test('first installation: the waiting hook and the limits it needs come along', (t) => {
  const home = mkdtempSync(path.join(os.tmpdir(), 'agent hooks '));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const plan = () => installPlan(home, {}).find((item) => item.host === 'claude');
  const claude = path.join(home, '.claude');
  mkdirSync(claude);
  writeFileSync(path.join(claude, 'settings.json'), '{"env":{"CLAUDE_CODE_STOP_HOOK_BLOCK_CAP":"8"}}');
  const first = plan();
  assert.ok(first.changes.some((c) => c.startsWith('+ SubagentStop: ')));
  install(first);
  const { env, hooks } = JSON.parse(readFileSync(first.file, 'utf8'));
  const stop = hooks.SubagentStop[0].hooks[0];
  // The wait ends before the hook's own timeout, and that before the agent counts as stalled.
  assert.ok(HOLD_MS < stop.timeout * 1000 && stop.timeout * 1000 < Number(env[STALL_ENV]));
  assert.equal(env.CLAUDE_CODE_STOP_HOOK_BLOCK_CAP, '1000');
  assert.equal(hooks.PostToolUse, undefined, 'ci_red_watch.mjs is for maintainers');
  assert.ok(existsSync(path.join(claude, LIMITS_BACKUP)), 'agents that run already keep their shorter wait');
  assert.equal(existsSync(path.join(claude, 'hooks')), false, 'nothing is copied');
  assert.equal(plan().changed, false);
});

test('a copy the user\'s own hook imports is compared, and brought up to date', (t) => {
  const home = mkdtempSync(path.join(os.tmpdir(), 'agent hooks '));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  const hooks = path.join(home, '.claude', 'hooks');
  mkdirSync(hooks, { recursive: true });
  const settings = path.join(home, '.claude', 'settings.json');
  writeFileSync(settings, JSON.stringify(before2027(hooks.replaceAll('\\', '/'))));
  writeFileSync(path.join(hooks, 'shell_segments.mjs'), 'old');
  writeFileSync(path.join(hooks, 'subagent_wait_slice.mjs'), "import './shell_segments.mjs';");
  const plan = () => installPlan(home, {}).find((item) => item.host === 'claude');
  assert.deepEqual(plan().stale, [], 'only a copy of ours imports it');
  assert.equal(plan().limits, false, 'the limits are as they have to be');
  install(plan());
  assert.deepEqual(plan().unused, [path.join(hooks, 'subagent_wait_slice.mjs')]);
  assert.equal(plan().changed, false);
  writeFileSync(path.join(hooks, 'deny_broad_search.mjs'), "import { a } from './shell_segments.mjs';");
  assert.equal(plan().changed, true);
  assert.ok(plan().changes.some((c) => c.startsWith('~ ')));
  const was = readFileSync(settings, 'utf8');
  install(plan());
  assert.equal(readFileSync(settings, 'utf8'), was);
  assert.deepEqual(readFileSync(path.join(hooks, 'shell_segments.mjs')), readFileSync(path.join(here, 'shell_segments.mjs')));
  assert.equal(plan().changed, false);
  assert.equal(existsSync(path.join(home, '.claude', LIMITS_BACKUP)), false);
});

test('--check names what is left of before and fails', (t) => {
  const home = mkdtempSync(path.join(os.tmpdir(), 'agent hooks '));
  t.after(() => rmSync(home, { recursive: true, force: true }));
  // A checkout of its own: whatever state the main checkout of this one is in.
  const dir = path.join(home, 'fushi', 'tool', 'claude_hooks');
  mkdirSync(dir, { recursive: true });
  for (const f of readdirSync(here)) if (/(?<!\.test)\.mjs$|\.json$/.test(f)) writeFileSync(path.join(dir, f), readFileSync(path.join(here, f)));
  const session = path.join(home, 'fushi', 'tool', 'cloud_session');
  mkdirSync(session);
  writeFileSync(path.join(session, 'environment.mjs'), readFileSync(path.join(here, '../cloud_session/environment.mjs')));
  const env = { ...process.env, CLAUDE_CONFIG_DIR: path.join(home, 'cc'), CODEX_HOME: path.join(home, 'cx') };
  mkdirSync(env.CLAUDE_CONFIG_DIR);
  const settings = path.join(env.CLAUDE_CONFIG_DIR, 'settings.json');
  writeFileSync(settings, JSON.stringify(before2027('C:/u/.claude/hooks')));
  const check = () => spawnSync(process.execPath, [path.join(dir, 'install_heavy_hooks.mjs')], { env, encoding: 'utf8' });
  const out = check();
  assert.equal(out.status, 1, out.stderr);
  for (const old of ['bash_static_path_rewriter.py', 'subagent_wait_slice.mjs', 'require_heavy_lease.mjs', 'subagent_hold_stop.mjs', 'ci_red_watch.mjs']) {
    assert.match(out.stdout, new RegExp(`^  - .*${old}`, 'm'), old);
  }
  assert.doesNotMatch(out.stdout, /deny_broad_search|auto_push/);
  for (const item of installPlan(home, env, dir)) install(item);
  const done = check();
  assert.equal(done.status, 0, done.stdout + done.stderr);
  assert.match(done.stdout, /claude hooks current/);
});

test('a linked worktree leads to its main checkout', (t) => {
  const root = mkdtempSync(path.join(os.tmpdir(), 'agent hooks '));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const main = path.join(root, 'main');
  const git = (...args) => execFileSync('git', ['-C', main, '-c', 'user.name=a', '-c', 'user.email=a@b', ...args], { stdio: 'ignore' });
  mkdirSync(main);
  git('init', '-q');
  git('commit', '-q', '--allow-empty', '-m', 'x');
  git('worktree', 'add', '-q', path.join(root, 'linked'));
  assert.equal(path.resolve(mainCheckout(path.join(root, 'linked'))), path.resolve(main));
  assert.equal(mainCheckout(main), main);
  assert.equal(mainCheckout(root), root, 'no checkout');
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
  assert.equal(readFileSync(`${claude.file}.bak-heavy-hooks`, 'utf8'), '{"edited":true}');
  assert.ok(plan().every((item) => !item.changed));
  writeFileSync(claude.file, 'incomplete');
  assert.throws(plan);
});
