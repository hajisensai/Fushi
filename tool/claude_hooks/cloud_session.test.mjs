// tool/cloud_session/session.mjs: a cloud session that writes code uses the scheduler. Here, not beside it: CI runs
// tool/claude_hooks/*.test.mjs.

import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync,
  writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';

import { ALLOWED, checkouts, cloudConfig, codexConfig, deskFor, mailboxFailure, mailboxNote, withSession } from '../cloud_session/session.mjs';

import { applySessionEnvironment, sessionFile, sessionWorkers } from '../cloud_session/environment.mjs';

const SESSION = fileURLToPath(new URL('../cloud_session/session.mjs', import.meta.url));
const ENV = {
  FUSHI_SESSION_SCHEDULER: 'standalone',
  FUSHI_CLOUD_BOX: 'https://github.com/me/box.git',
  FUSHI_CLOUD_FIRE_URL: 'https://api.anthropic.com/v1/claude_code/routines/trig_1/fire',
  FUSHI_CLOUD_TOKEN: 'secret-token',
};

const SECOND = {
  FUSHI_CLOUD_FIRE_URL_2: ENV.FUSHI_CLOUD_FIRE_URL.replace('trig_1', 'trig_2'),
  FUSHI_CLOUD_TOKEN_2: 'private-trigger-2',
};

const CODEX = {
  FUSHI_CODEX_BOX: 'https://github.com/me/codex-sessions.git',
  FUSHI_CODEX_ENV: 'my_workspace~asenvcfg_saved',
};
const read = (file) => JSON.parse(readFileSync(file, 'utf8'));
const keys = (text) => Object.fromEntries(text.trim().split('\n').map((l) => l.split(/=(.*)/).slice(0, 2)));

// Git probes may only access the local test mirrors. Never use a developer's
// provider configuration, credentials, hooks, or scheduler in these tests.
function sandbox(home, extra = {}) {
  const base = Object.fromEntries(Object.entries(process.env)
    .filter(([k]) => !/^(CI$|DIST_CHECKOUT$|PATH$|CLAUDE_|CODEX_|FUSHI_|GIT_)/i.test(k)));
  return {
    ...base, HOME: home, USERPROFILE: home, PATH: process.env.PATH,
    GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null',
    GIT_ALLOW_PROTOCOL: 'file', ...extra,
  };
}

function temp(t) {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'fushi-session-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

function repo(dir, origin) {
  mkdirSync(dir, { recursive: true });
  execFileSync('git', ['init', '--quiet', dir]);
  execFileSync('git', ['-C', dir, 'remote', 'add', 'origin', origin]);
}

test('安装：hook 与放行各登记一次，原有设置不动', () => {
  const old = { model: 'x', permissions: { allow: ['Bash', 'Read'], deny: ['WebFetch(domain:a)'] } };
  const once = withSession(old);
  assert.deepEqual(withSession(once), once);
  assert.equal(once.model, 'x');
  assert.deepEqual(once.permissions.deny, old.permissions.deny);
  assert.ok(ALLOWED.every((a) => once.permissions.allow.includes(a)) && once.permissions.allow.includes('Read'));
  assert.equal(once.hooks.SessionStart.length, 1);
  assert.equal(once.hooks.PreToolUse.length, 1);
  const file = /node "(.*)"/.exec(once.hooks.PreToolUse[0].hooks[0].command)[1];
  assert.ok(existsSync(file), file);
  // The red CI hook, from the seed; Codex has no such thing.
  assert.equal(once.hooks.PostToolUse.length, 1);
  const red = /node "(.*)"/.exec(once.hooks.PostToolUse[0].hooks[0].command)[1];
  assert.ok(existsSync(red), red);
  assert.equal(withSession({}, undefined, 'codex').hooks.PostToolUse, undefined);
});

test('配置：缺一项就说缺什么；分片不归它跑，有活就叫第一台', () => {
  const at = { desk: 'd20261225xabcdef01', box: 'b', tokenFile: '/t' };
  assert.match(cloudConfig({ ...ENV, FUSHI_CLOUD_TOKEN: ' ' }, at).why, /FUSHI_CLOUD_TOKEN$/);
  assert.match(cloudConfig({ ...ENV, FUSHI_CLOUD_MACHINES: '17' }, at).why, /1\.\.16/);
  const { config } = cloudConfig(ENV, at);
  assert.deepEqual(
    [config.machines, config.countForCi, config.sparing, config.desk],
    [16, false, false, at.desk],
  );
  assert.ok(!JSON.stringify(config).includes('secret-token'), '令牌只在它自己的文件里');
});

test('信箱里的位置：几天内沿用，旧了或不认识就换新的', () => {
  const now = new Date('2026-12-25T03:00:00Z');
  assert.equal(deskFor(undefined, now, '01234567'), 'd20261225x01234567');
  assert.equal(deskFor('d20261223xabcdef01', now, '01234567'), 'd20261223xabcdef01');
  assert.equal(deskFor('d20261221xabcdef01', now, '01234567'), 'd20261225x01234567');
  assert.equal(deskFor('d20991231xabcdef01', now, '01234567'), 'd20261225x01234567');
  assert.equal(deskFor('cloud', now, '01234567'), 'd20261225x01234567');
});

test('会话开始：用挂在会话上的信箱检出的地址，别的仓库也有调度器用', (t) => {
  const dir = temp(t);
  repo(path.join(dir, 'work', 'fushi-layout'), 'https://github.com/hajisensai/fushi-layout.git');
  // What the session's git goes by, not what the owner typed.
  const proxied = path.join(dir, 'mirror', 'Me', 'box.git').replaceAll('\\', '/');
  execFileSync('git', ['init', '--quiet', '--bare', proxied]);
  repo(path.join(dir, 'work', 'box'), proxied);
  assert.equal(checkouts(path.join(dir, 'work', 'fushi-layout')).length, 2);
  const home = path.join(dir, 'home');
  mkdirSync(home);
  const run = (env) =>
    execFileSync(process.execPath, [SESSION, '--configure'], {
      encoding: 'utf8',
      stdio: 'pipe',
      env: sandbox(home, { ...env, CLAUDE_PROJECT_DIR: path.join(dir, 'work', 'fushi-layout') }),
    });
  const said = keys(run(ENV));
  assert.equal(path.resolve(said.FUSHI_SESSION_CHECKOUT), path.resolve(path.dirname(SESSION), '..', '..'));
  const cloud = path.join(path.dirname(said.FUSHI_DIST_CONFIG), 'cloud.local.json');
  const config = JSON.parse(readFileSync(cloud, 'utf8'));
  assert.equal(config.box, proxied);
  assert.equal(config.projectRepository, 'me/box');
  assert.equal(readFileSync(config.tokenFile, 'utf8'), 'secret-token');
  run(ENV);
  assert.equal(JSON.parse(readFileSync(cloud, 'utf8')).desk, config.desk, '同一会话再开始，还是同一个位置');
  writeFileSync(cloud, '{');
  run({ ...ENV, FUSHI_CLOUD_TOKEN: '' });
  assert.ok(!existsSync(cloud), '不留解析失败的空配置');
  assert.ok(!existsSync(config.tokenFile), '不留已经撤掉的令牌');
});


test('Codex 宿主只登记两种 hook，保留用户自己的设置，不自动放权或信任', (t) => {
  const home = temp(t);
  const codexHome = path.join(home, 'other settings');
  mkdirSync(codexHome);
  const hooks = path.join(codexHome, 'hooks.json');
  const unrelated = { type: 'command', command: 'audit --file require_heavy_lease.mjs' };
  const prev = withSession({}, '/old/seed/tool/cloud_session', 'codex');
  prev.hooks.PreToolUse[0].hooks.push(unrelated);
  writeFileSync(hooks, JSON.stringify(prev));
  const run = () => execFileSync(process.execPath, [SESSION, '--install', 'codex'], {
    env: sandbox(home, { CODEX_HOME: codexHome }), encoding: 'utf8',
  });
  assert.match(run(), /trust/);
  const once = read(hooks);
  run();
  assert.deepEqual(read(hooks), once);
  assert.deepEqual(Object.keys(once), ['hooks']);
  const { PreToolUse: pre, SessionStart: start } = once.hooks;
  assert.equal(start.length, 1);
  assert.match(start[0].hooks[0].command, /\/cloud_session\/start.sh" codex$/);
  assert.equal(pre.length, 2);
  assert.deepEqual(pre[0].hooks, [unrelated]);
  assert.equal(pre[1].matcher, '^Bash$');
  assert.match(pre[1].hooks[0].command, /\/require_heavy_lease\.mjs" --codex$/);
  assert.ok(!JSON.stringify(once).includes('/old/seed/'));
  assert.deepEqual(readdirSync(codexHome), ['hooks.json']);
  assert.ok(!existsSync(path.join(home, '.claude')));
  assert.ok(!existsSync(path.join(home, '.codex')));
  assert.throws(() => withSession({}, 'location', 'both'));
});

test('两家不共用信箱，拒绝本机的默认信箱、错误环境 ID 和错误触发地址', () => {
  const at = { desk: 'd20261225xabcdef01', box: CODEX.FUSHI_CODEX_BOX };
  const conflict = { ...CODEX, FUSHI_CLOUD_BOX: 'git@github.com:Me/Codex-Sessions.git' };
  assert.match(codexConfig(conflict, at).why, /separate/);
  for (const box of ['https://github.com/me/fushi-cloud-box.git', 'https://github.com/me/fushi-codex-box.git']) {
    assert.match(codexConfig({ ...CODEX, FUSHI_CODEX_BOX: box }, { ...at, box }).why, /dedicated/);
    assert.match(cloudConfig({ ...ENV, FUSHI_CLOUD_BOX: box }, { ...at, box }).why, /dedicated/);
  }
  for (const id of ['--help', 'asenvcfg_base', 'a~asenvcfg_base', 'a~not_saved']) {
    assert.match(codexConfig({ ...CODEX, FUSHI_CODEX_ENV: id }, at).why, /FUSHI_CODEX_ENV/);
  }
  for (const n of ['0', '17', '1.5']) {
    assert.match(codexConfig({ ...CODEX, FUSHI_CODEX_MACHINES: n }, at).why, /1\.\.16/);
  }
  assert.match(codexConfig(CODEX, { ...at, box: 'https://example.invalid/a/b.git' }).why, /github/);
  for (const url of ['https://example.invalid/fire', 'https://api.anthropic.com.evil.invalid/x/fire']) {
    assert.match(cloudConfig({ ...ENV, FUSHI_CLOUD_FIRE_URL: url }, at).why, /FUSHI_CLOUD_FIRE_URL/);
  }
});

function mirrors(dir) {
  const mirror = path.join(dir, 'mirror', 'me');
  const bin = path.join(dir, 'commands');
  mkdirSync(bin);
  writeFileSync(path.join(bin, process.platform === 'win32' ? 'codex.exe' : 'codex'), '#!/bin/sh\nexit 97\n', { mode: 0o755 });
  for (const name of ['box.git', 'codex-sessions.git']) {
    execFileSync('git', ['init', '--quiet', '--bare', path.join(mirror, name)]);
  }
  return {
    PATH: bin + path.delimiter + process.env.PATH,
    // Session probes run in os.tmpdir(). Resolve only this fixed path in
    // our private directory, with all network transports disabled.
    TMPDIR: dir, TEMP: dir, TMP: dir,
    GIT_CONFIG_COUNT: '1',
    GIT_CONFIG_KEY_0: 'url../mirror/me/.insteadOf',
    GIT_CONFIG_VALUE_0: 'https://github.com/me/',
  };
}

test('多账户共用一个 Claude 池，按编号选取有效触发器，保留旧版单账户格式', () => {
  const at = { desk: 'd20261225xabcdef01', box: ENV.FUSHI_CLOUD_BOX, tokenFile: '/private/token' };
  const { config: single } = cloudConfig(ENV, at);
  assert.deepEqual(single, {
    machines: 16, box: at.box, desk: at.desk, countForCi: false, sparing: false,
    fireUrl: ENV.FUSHI_CLOUD_FIRE_URL, tokenFile: at.tokenFile,
  });
  const only = cloudConfig({ FUSHI_CLOUD_BOX: at.box, ...SECOND }, at);
  assert.deepEqual(only.config, {
    ...single, fireUrl: SECOND.FUSHI_CLOUD_FIRE_URL_2, tokenFile: '/private/token_2',
  });
  assert.deepEqual(only.warnings, []);
  const ten = ENV.FUSHI_CLOUD_FIRE_URL.replace('trig_1', 'trig_10');
  const { config, warnings } = cloudConfig({
    ...ENV, FUSHI_CLOUD_MACHINES: '7', FUSHI_CLOUD_FIRE_URL_10: ten, FUSHI_CLOUD_TOKEN_10: 'ten-secret',
    FUSHI_CLOUD_FIRE_URL_5: SECOND.FUSHI_CLOUD_FIRE_URL_2, FUSHI_CLOUD_TOKEN_5: 'duplicate-secret',
    FUSHI_CLOUD_FIRE_URL_3: 'https://example.invalid/wrong/fire', FUSHI_CLOUD_TOKEN_3: 'invalid-secret',
    FUSHI_CLOUD_TOKEN_4: 'missing-url', FUSHI_CLOUD_FIRE_URL_6: ten, FUSHI_CLOUD_TOKEN_6: 'bad\nvalue',
    FUSHI_CLOUD_FIRE_URL_7: ten, FUSHI_CLOUD_TOKEN_7: '  ', ...SECOND,
  }, at);
  assert.deepEqual(config, {
    ...single, machines: 7, accounts: [
      { fireUrl: SECOND.FUSHI_CLOUD_FIRE_URL_2, tokenFile: '/private/token_2' },
      { fireUrl: ten, tokenFile: '/private/token_10' },
    ],
  });
  assert.equal(warnings.length, 5);
  assert.match(warnings.join('\n'), /FUSHI_CLOUD_FIRE_URL_5 duplicates/);
  assert.doesNotMatch(JSON.stringify({ config, warnings }), /secret|private-trigger|missing-url|bad\\nvalue/);
});

test('只落盘有效触发器，移除旧令牌且不碰旁边的文件，启动日志不打印值', (t) => {
  const dir = temp(t);
  const home = path.join(dir, 'home');
  const work = path.join(dir, 'work');
  mkdirSync(work);
  const urls = mirrors(dir);
  const run = (env) => {
    const result = spawnSync(process.execPath, [SESSION, '--configure', 'codex'], {
      cwd: work, env: sandbox(home, { ...urls, ...env }), encoding: 'utf8',
    });
    assert.equal(result.status, 0, result.stderr);
    assert.doesNotMatch(result.stdout + result.stderr, /secret-token|private-trigger|bogus-key/);
    return result;
  };
  const first = run({ ...ENV, ...SECOND, ...CODEX });
  const config = path.dirname(keys(first.stdout).FUSHI_DIST_CONFIG);
  const cloud = path.join(config, 'cloud.local.json');
  const { tokenFile, accounts } = read(cloud);
  assert.equal(accounts.length, 1);
  assert.equal(readFileSync(tokenFile, 'utf8'), ENV.FUSHI_CLOUD_TOKEN);
  const second = accounts[0].tokenFile;
  assert.equal(readFileSync(second, 'utf8'), SECOND.FUSHI_CLOUD_TOKEN_2);
  if (process.platform !== 'win32') {
    for (const file of [tokenFile, second]) assert.equal(statSync(file).mode & 0o777, 0o600);
  }
  const modified = () => [cloud, tokenFile, second].map((file) => statSync(file).mtimeMs);
  const before = modified();
  run({ ...ENV, ...SECOND, ...CODEX });
  assert.deepEqual(modified(), before, '相同配置不重置触发器退避');
  for (const file of readdirSync(config).filter((f) => f.endsWith('.json'))) {
    assert.doesNotMatch(readFileSync(path.join(config, file), 'utf8'), /private-trigger|secret-token/);
  }
  const keep = path.join(config, 'token_backup');
  writeFileSync(keep, 'leave this');
  // A prior config cannot authorize deleting files elsewhere.
  writeFileSync(cloud, JSON.stringify({ ...read(cloud), accounts: [{ tokenFile: keep }] }));
  const after = run({ ...ENV, ...SECOND, FUSHI_CLOUD_FIRE_URL: 'bogus-key', ...CODEX });
  assert.match(after.stderr, /FUSHI_CLOUD_FIRE_URL/);
  assert.equal(keys(after.stdout).FUSHI_SESSION_PROVIDERS, 'claude,codex');
  assert.equal(read(cloud).tokenFile, second);
  assert.ok(!('accounts' in read(cloud)));
  assert.ok(!existsSync(tokenFile));
  run({ ...ENV, ...SECOND, FUSHI_CLOUD_FIRE_URL_2: ENV.FUSHI_CLOUD_FIRE_URL });
  assert.equal(read(cloud).tokenFile, tokenFile);
  assert.ok(!existsSync(second));
  run(CODEX);
  assert.ok(!existsSync(cloud) && !existsSync(tokenFile));
  assert.equal(readFileSync(keep, 'utf8'), 'leave this');
});

test('信箱读不到：说清原因；云端会话没有权限时给出挂仓库和重跑的做法，不带地址里的凭据', () => {
  const denied = { status: 128, stderr: "fatal: could not read Username for 'https://github.com': terminal prompts disabled" };
  assert.equal(mailboxFailure(denied), 'no access');
  assert.equal(mailboxFailure({ status: 128, stderr: 'remote: Repository not found.' }), 'no access');
  assert.equal(mailboxFailure({ code: 'ETIMEDOUT', signal: 'SIGTERM', stderr: '' }), 'no answer within 30 s');
  assert.equal(mailboxFailure({ status: 128, stderr: 'fatal: unable to access: Could not resolve host' }), 'git exited with 128');
  const box = 'https://user:secret-token@github.com/Me/Box.git';
  const note = mailboxNote('shared', box, 'no access', { CLAUDE_CODE_REMOTE: 'true' }, '/opt/seed');
  assert.match(note, /add_repo tool \(owner me, repo box, access push/);
  assert.match(note, /FUSHI_SESSION_FRESH=1 bash "\/opt\/seed\/tool\/cloud_session\/start\.sh" claude < \/dev\/null/);
  assert.doesNotMatch(note, /secret-token|\n/);
  // Attaching a repository helps neither a network failure nor another host.
  assert.doesNotMatch(mailboxNote('shared', box, 'no answer within 30 s', { CLAUDE_CODE_REMOTE: 'true' }), /add_repo/);
  assert.doesNotMatch(mailboxNote('codex', box, 'no access', {}), /add_repo/);
});

test('嵌套的外仓切换两家和单家，坏信箱只停一家，保留同一个位置和有效的空 workers 文件', (t) => {
  const dir = temp(t);
  const home = path.join(dir, 'home');
  const repos = path.join(dir, 'repos');
  const guest = path.join(repos, 'guest');
  const fushi = path.join(repos, 'fushi');
  const sub = path.join(guest, 'crates', 'foo');
  repo(guest, 'https://github.com/me/guest.git');
  repo(fushi, 'https://github.com/me/fushi.git');
  mkdirSync(sub, { recursive: true });
  mkdirSync(path.join(fushi, 'fushi', 'tool'), { recursive: true });
  writeFileSync(path.join(fushi, 'fushi', 'tool', 'heavy.dart'), '');
  assert.equal(checkouts(sub)[0], guest);
  const urls = mirrors(dir);
  const run = (env, cwd = sub, host = 'codex') =>
    keys(execFileSync(process.execPath, [SESSION, '--configure', host], {
      cwd, env: sandbox(home, { ...urls, ...env }), encoding: 'utf8', stdio: 'pipe',
    }));
  const both = run({ ...ENV, ...CODEX, FUSHI_CODEX_MACHINES: '2' });
  assert.equal(both.FUSHI_SESSION_CHECKOUT, path.resolve(path.dirname(SESSION), '..', '..'));
  assert.equal(both.FUSHI_SESSION_PROVIDERS, 'claude,codex');
  assert.deepEqual(read(both.FUSHI_DIST_CONFIG), { workers: [] });
  const conf = path.dirname(both.FUSHI_DIST_CONFIG);
  const a = path.join(conf, 'cloud.local.json');
  const b = path.join(conf, 'codex.local.json');
  const desk = read(a).desk;
  assert.equal(read(b).desk, desk);
  assert.equal(read(b).env, CODEX.FUSHI_CODEX_ENV);
  assert.equal(read(b).machines, 2);
  for (const file of [a, b]) {
    assert.equal(read(file).countForCi, false);
    assert.equal(read(file).sparing, false);
    if (process.platform !== 'win32') assert.equal(statSync(file).mode & 0o777, 0o600);
    assert.ok(!readFileSync(file, 'utf8').includes(ENV.FUSHI_CLOUD_TOKEN));
  }
  const token = read(a).tokenFile;
  const shared = run({ ...ENV, ...CODEX, FUSHI_SESSION_SCHEDULER: 'shared', FUSHI_CLOUD_MACHINES: 'invalid' });
  assert.equal(shared.FUSHI_SESSION_PROVIDERS, 'shared');
  const descriptor = shared.FUSHI_DIST_CONFIG + '.session';
  assert.deepEqual(read(descriptor), { desk, box: ENV.FUSHI_CLOUD_BOX });
  assert.ok(!existsSync(a) && !existsSync(b) && !existsSync(token));
  assert.match(shared.FUSHI_SESSION_NOTE,
    /FUSHI_CLOUD_FIRE_URL, FUSHI_CLOUD_MACHINES, FUSHI_CLOUD_TOKEN, FUSHI_CODEX_BOX, FUSHI_CODEX_ENV\./);
  assert.doesNotMatch(shared.FUSHI_SESSION_NOTE, /secret-token|invalid/);
  assert.match(run({ FUSHI_CLOUD_BOX: ENV.FUSHI_CLOUD_BOX, FUSHI_SESSION_SCHEDULER: 'Standalone' }).FUSHI_SESSION_NOTE,
    /must be shared or standalone/);
  assert.equal(run({ FUSHI_CLOUD_BOX: ENV.FUSHI_CLOUD_BOX }).FUSHI_SESSION_NOTE, undefined);
  assert.equal(read(descriptor).desk, desk);
  // With nothing said, a session that can launch machines schedules them itself.
  // Without the credentials it hands its jobs to the owner's scheduler.
  const unset = run({ ...ENV, FUSHI_SESSION_SCHEDULER: '' });
  assert.equal(unset.FUSHI_SESSION_PROVIDERS, 'claude');
  assert.equal(unset.FUSHI_SESSION_NOTE, undefined);
  assert.ok(existsSync(a) && !existsSync(descriptor));
  const noToken = run({ ...ENV, FUSHI_SESSION_SCHEDULER: '', FUSHI_CLOUD_TOKEN: '' });
  assert.equal(noToken.FUSHI_SESSION_PROVIDERS, 'shared');
  assert.ok(!existsSync(a) && existsSync(descriptor));
  // The Fushi checkout's own scheduler runs its commands: one from before the
  // shared mode would find no machine at all.
  const old = run({ ...ENV, FUSHI_SESSION_SCHEDULER: 'shared' }, fushi, 'claude');
  assert.equal(old.FUSHI_SESSION_PROVIDERS, 'claude');
  assert.match(old.FUSHI_SESSION_NOTE, /too old/);
  assert.ok(existsSync(a) && !existsSync(descriptor));
  mkdirSync(path.join(fushi, 'fushi', 'tool', 'sched'));
  writeFileSync(path.join(fushi, 'fushi', 'tool', 'sched', 'sched_session_queue.dart'), '');
  assert.equal(run({ FUSHI_CLOUD_BOX: ENV.FUSHI_CLOUD_BOX }, fushi, 'claude').FUSHI_SESSION_PROVIDERS, 'shared');
  const codexOnly = run(CODEX, fushi, 'claude');
  assert.ok(!existsSync(descriptor));
  assert.equal(codexOnly.FUSHI_SESSION_CHECKOUT, fushi);
  assert.equal(codexOnly.FUSHI_SESSION_PROVIDERS, 'codex');
  assert.ok(!existsSync(a) && !existsSync(token));
  assert.equal(read(b).desk, desk);
  const noCodex = run({ ...ENV, ...CODEX, FUSHI_CODEX_BOX: 'https://github.com/me/absent.git' });
  assert.equal(noCodex.FUSHI_SESSION_PROVIDERS, 'claude');
  assert.match(noCodex.FUSHI_SESSION_NOTE, /codex mailbox me\/absent cannot be read .*stay on this machine\.$/);
  assert.equal(read(a).desk, desk);
  assert.ok(!existsSync(b));
  assert.equal(run({ ...CODEX, PATH: path.join(dir, 'no-cli') }).FUSHI_SESSION_PROVIDERS, '',
    '没有 CLI 就不宣称能叫 Codex');
  assert.equal(run({}).FUSHI_SESSION_PROVIDERS, '');
  assert.ok(!existsSync(a) && !existsSync(token));
  assert.deepEqual(read(sessionWorkers(home)), { workers: [] });
});

test('只有预装 seed 的执行器能恢复环境，保留 CI、worker、显式禁用和自选配置', (t) => {
  const home = temp(t);
  const base = path.join(home, 'cache');
  const flutter = path.join(base, 'flutter');
  const runner = path.join(base, 'seed', 'tool', 'claude_hooks', 'heavy_exec.mjs');
  mkdirSync(path.dirname(sessionFile(home)), { recursive: true });
  writeFileSync(sessionWorkers(home), '{"workers": []}');
  writeFileSync(sessionFile(home), JSON.stringify({ base, flutter, PATH: 'wrong', FUSHI_CLOUD_TOKEN: 'wrong' }));
  const clean = { PATH: 'keep', FUSHI_HEAVY_BUDGET_MB: '6500' };
  const env = { ...clean, FUSHI_CLOUD_TOKEN: 'secret', FUSHI_CLOUD_TOKEN_2: 'two', FUSHI_CLOUD_TOKEN_90: 'ninety' };
  for (const extra of [{ CI: 'true' }, { DIST_CHECKOUT: 'yes' }, { FUSHI_HEAVY_LEASE: '1' },
    { FUSHI_HEAVY: 'off' }, { FUSHI_DIST_CONFIG: '/own' }]) {
    const input = { ...env, ...extra };
    assert.equal(applySessionEnvironment(runner, input, home), false);
    assert.deepEqual(input, { ...clean, ...extra }, '跳过调度也不把凭据交给命令');
  }
  for (const wrong of ['relative', path.join(home, 'seed/tool/claude_hooks/heavy_exec.mjs')]) {
    assert.equal(applySessionEnvironment(wrong, env, home), false);
  }
  assert.equal(applySessionEnvironment(runner, env, home), true);
  const once = { ...env };
  assert.equal(applySessionEnvironment(runner, env, home), true);
  assert.deepEqual(env, once);
  assert.equal(env.FUSHI_DIST_CONFIG, sessionWorkers(home));
  assert.equal(env.FUSHI_HEAVY_BUDGET_MB, '6500');
  assert.ok(!('FUSHI_SCHED_SCOPE' in env), '用哪个调度器由检出自己的代码决定（BUG-6971）');
  const alone = { ...clean, FUSHI_SCHED_SCOPE: 'private' };
  assert.equal(applySessionEnvironment(runner, alone, home), true, '私有调度器照样要会话的机器配置');
  assert.equal(alone.FUSHI_SCHED_SCOPE, 'private');
  assert.equal(alone.FUSHI_DIST_CONFIG, sessionWorkers(home));
  assert.ok(!Object.keys(env).some((k) => k.startsWith('FUSHI_CLOUD_TOKEN')));
  assert.equal(env.PATH.split(path.delimiter)[0], path.join(flutter, 'bin'));
  assert.equal(env.PATH.split(path.delimiter).at(-1), 'keep');
});

const win = process.platform === 'win32';
const bash = win
  ? process.env.PATH.split(';').map((d) => path.resolve(d, '..', 'bin', 'bash.exe')).find(existsSync)
  : 'bash';

test('真实启动脚本为两个宿主准备环境，新的 shell 使用同一配置，Codex 单家不提示转交', (t) => {
  const home = path.join(temp(t), 'home');
  mkdirSync(home);
  const urls = mirrors(home);
  const base = path.join(home, 'cloud cache');
  const seed = path.join(base, 'seed');
  const root = path.join(seed, 'tool');
  const tools = path.resolve(path.dirname(SESSION), '..');
  const dir = path.join(root, 'cloud_session');
  const units = path.join(root, 'cloud_units');
  const hooks = path.join(root, 'claude_hooks');
  const shellEnv = path.join(home, 'claude-env');
  const flutter = path.join(base, 'flutter');
  const dart = path.join(flutter, 'bin', 'cache', 'dart-sdk', 'bin', win ? 'dart.exe' : 'dart');
  for (const d of [dir, units, hooks, path.dirname(dart), path.join(seed, '.dart_tool')]) mkdirSync(d, { recursive: true });
  for (const name of ['session.mjs', 'environment.mjs', 'setup.sh', 'start.sh']) {
    copyFileSync(path.join(tools, 'cloud_session', name), path.join(dir, name));
  }
  for (const file of readdirSync(path.join(tools, 'claude_hooks'))) {
    if (/(\.mjs|\.json)$/.test(file) && !file.endsWith('.test.mjs')) {
      copyFileSync(path.join(tools, 'claude_hooks', file), path.join(hooks, file));
    }
  }
  copyFileSync(path.join(tools, 'cloud_units', 'env.sh'), path.join(units, 'env.sh'));
  mkdirSync(path.join(base, 'bin'));
  writeFileSync(path.join(units, 'setup.sh'), 'exit 0\n');
  writeFileSync(path.join(units, 'prepare.sh'), 'exit 77\n');
  writeFileSync(path.join(seed, '.dart_tool', 'package_config.json'), JSON.stringify({
    flutterRoot: pathToFileURL(flutter).href,
  }));
  writeFileSync(dart, ['#!/bin/sh', 'case "$2 $3" in',
    '*/git_transfer.dart*update) echo update >> "$TMPDIR/steps"; echo "it took more than 90s"; exit 1 ;;',
    '*/disk_room.dart*session) echo "$4" >> "$TMPDIR/steps"',
    '  if [ "$4" = --if-short ]; then',
    '    if [ -e "$TMPDIR/short" ]; then echo "Disk: 16.0 GB free after deleting 9.0 GB nobody used."; fi; exit 0',
    '  fi',
    '  echo "$4" >> "$TMPDIR/cleaned"; echo "Disk: 20.0 GB free, nothing to delete." ;;',
    '*) printf "%s\\n" "$FUSHI_DIST_CONFIG" "$FUSHI_SCHED_SCOPE" "$FUSHI_HEAVY_BUDGET_MB" ;;',
    'esac', ''].join('\n'), { mode: 0o755 });
  const run = (file, host, extra = {}, input = JSON.stringify({ cwd: home })) => execFileSync(bash, [
    '--noprofile', '--norc', path.join(dir, file), host,
  ], {
    cwd: home, encoding: 'utf8', stdio: 'pipe', input,
    env: sandbox(home, {
      ...urls, FUSHI_CLOUD_BASE: base, FUSHI_SESSION_FRESH: '1', TMPDIR: home,
      CLAUDE_ENV_FILE: shellEnv, ...extra,
    }),
  });
  run('setup.sh', 'codex');
  assert.ok(existsSync(path.join(home, '.codex', 'hooks.json')));
  // fushi/tool/disk/room.dart kDisposableMark.
  assert.ok(existsSync(path.join(base, 'disposable-machine')));
  assert.ok(!existsSync(path.join(home, '.claude')));
  const codex = JSON.parse(run('start.sh', 'codex', CODEX)).hookSpecificOutput;
  const log = path.join(home, 'fushi-cloud-session.log');
  const diagnostic = () => existsSync(log) ? readFileSync(log, 'utf8') : 'no log';
  assert.equal(codex.hookEventName, 'SessionStart');
  assert.match(codex.additionalContext, /Cloud pools: codex\./, diagnostic());
  assert.match(codex.additionalContext, /single heavy command as usual.*heavy_exec\.mjs.*compound command.*normal permissions/);
  assert.doesNotMatch(codex.additionalContext, /fushi-handoff/);
  assert.ok(!existsSync(shellEnv));
  const ignored = JSON.parse(run('start.sh', 'codex', { CI: 'true' })).hookSpecificOutput;
  assert.match(ignored.additionalContext, /setup skipped/);
  assert.doesNotMatch(ignored.additionalContext, /Cloud pools/);
  assert.deepEqual(Object.keys(read(sessionFile(home))).sort(), ['base', 'flutter']);
  const env = sandbox(home);
  const runner = path.join(hooks, 'heavy_exec.mjs');
  assert.equal(applySessionEnvironment(runner, env, home), true);
  assert.equal(env.FUSHI_DIST_CONFIG, sessionWorkers(home));
  assert.equal(env.FUSHI_HEAVY_BUDGET_MB, '12288');
  assert.ok(!('FUSHI_SCHED_SCOPE' in env));
  // Even a tool that enters the scheduler itself gets the configuration
  // in a fresh shell. The hook must not queue the orchestration twice.
  const response = JSON.parse(execFileSync(process.execPath, [path.join(hooks,'require_heavy_lease.mjs'),'--codex'], {
    cwd: home, env: sandbox(home), encoding: 'utf8',
    input: JSON.stringify({ hook_event_name: 'PreToolUse', tool_name: 'Bash', cwd: seed,
      tool_input: { command: 'bash tool/native_libs.sh' } }),
  })).hookSpecificOutput;
  assert.match(response.updatedInput.command, /heavy_exec\.mjs" --session-env bash tool\/native_libs\.sh$/);
  assert.equal(execFileSync(process.execPath,[runner,'--session-env',process.execPath,'-p','process.env.FUSHI_DIST_CONFIG'],{
    cwd:home,env:sandbox(home),encoding:'utf8',
  }).trim(),sessionWorkers(home));
  if (!win) {
    // On the target Linux OS the actual runner executes a stand-in Dart in a
    // clean process. Windows requires a PE binary in place of this stub.
    mkdirSync(path.join(seed, 'fushi', 'tool'), { recursive: true });
    writeFileSync(path.join(seed, 'fushi', 'tool', 'heavy.dart'), '');
    const result = execFileSync(process.execPath, [runner, 'flutter', 'test'], {
      cwd: seed, env: sandbox(home), encoding: 'utf8',
    });
    assert.deepEqual(result.trim().split('\n'), [sessionWorkers(home), '', '12288']);
  }
  assert.equal(run('start.sh', 'claude', ENV), '', '本机 Claude 会话不被云端启动脚本接管');
  // More than a pipe holds: a script that ends without reading it fails its host's write (EPIPE), here every time.
  const long = JSON.stringify({ cwd: home, prompt: 'x'.repeat(1 << 20) });
  assert.equal(run('start.sh', 'claude', ENV, long), '');
  assert.match(run('start.sh', 'claude', { CI: 'true', CLAUDE_CODE_REMOTE: 'true' }, long), /setup skipped/);
  run('setup.sh', 'claude');
  // Force the dependency preparation child to run, and check what actually
  // reaches it (the values themselves never go to a log).
  writeFileSync(path.join(seed, 'pubspec.lock'), '');
  writeFileSync(path.join(units, 'prepare.sh'), [
    'set -eu',
    '[ -z "${FUSHI_CLOUD_TOKEN+x}" ] && [ -z "${FUSHI_CLOUD_TOKEN_2+x}" ] || exit 77',
    ': > "$2/.prepared"',
    '',
  ].join('\n'));
  const claude = run('start.sh', 'claude', { ...ENV, ...SECOND, CLAUDE_CODE_REMOTE: 'true' });
  assert.ok(existsSync(path.join(seed, '.prepared')), diagnostic());
  assert.match(claude, /Cloud pools: claude\./, diagnostic());
  assert.match(claude, /fushi-handoff/);
  assert.match(readFileSync(shellEnv, 'utf8'), /export FUSHI_DIST_CONFIG=/);
  assert.match(readFileSync(shellEnv, 'utf8'), /unset FUSHI_CLOUD_TOKEN_2/);
  assert.doesNotMatch(readFileSync(shellEnv, 'utf8'), /FUSHI_SCHED_SCOPE/);
  assert.doesNotMatch(claude, /cached seed/);
  if (!win) {
    // Cleaned up once a start, before the dependencies are prepared.
    assert.match(claude, /^Disk: 20\.0 GB free, nothing to delete\.$/m, diagnostic());
    const cleaned = readFileSync(path.join(home, 'cleaned'), 'utf8').trim().split('\n');
    assert.deepEqual([...new Set(cleaned)], [`--checkout=${seed}`]);
    // An update that failed keeps the seed it had, and says why.
    const stale = run('start.sh', 'claude', { ...ENV, CLAUDE_CODE_REMOTE: 'true', FUSHI_SESSION_FRESH: '' });
    assert.match(stale, /Using the cached seed because its update failed: it took more than 90s\./, diagnostic());
    assert.match(stale, /Cloud pools: claude\./);
    assert.doesNotMatch(stale, /Before updating the seed/);
    // A full disk is made room on before the seed is written to, and it says so.
    const steps = path.join(home, 'steps');
    rmSync(steps);
    writeFileSync(path.join(home, 'short'), '');
    const full = run('start.sh', 'claude', { ...ENV, CLAUDE_CODE_REMOTE: 'true', FUSHI_SESSION_FRESH: '' });
    assert.match(full, /Before updating the seed: Disk: 16\.0 GB free after deleting 9\.0 GB/, diagnostic());
    assert.deepEqual(readFileSync(steps, 'utf8').trim().split('\n'), ['--if-short', 'update', `--checkout=${seed}`]);
    // Not even its log can be written there: cleaned up all the same.
    rmSync(steps);
    rmSync(log);
    mkdirSync(log);
    assert.match(run('start.sh', 'claude', { ...ENV, CLAUDE_CODE_REMOTE: 'true', FUSHI_SESSION_FRESH: '' }), /Before updating the seed: Disk: 16/);
    assert.deepEqual(readFileSync(steps, 'utf8').trim().split('\n'), ['--if-short', 'update', `--checkout=${seed}`]);
    rmSync(log, { recursive: true });
  }
  assert.doesNotMatch(claude + diagnostic() + readFileSync(shellEnv, 'utf8'), /secret-token|private-trigger/);
  assert.equal(execFileSync(process.execPath, [runner, '--session-env', process.execPath, '-p',
    'Object.keys(process.env).filter((k) => k.startsWith("FUSHI_CLOUD_TOKEN")).length'], {
    cwd: home, env: sandbox(home, { ...ENV, ...SECOND }), encoding: 'utf8',
  }).trim(), '0');
  mkdirSync(path.join(seed, 'fushi', 'tool', 'sched'), { recursive: true });
  writeFileSync(path.join(seed, 'fushi', 'tool', 'sched', 'sched_session_queue.dart'), '');
  const alone = run('start.sh', 'claude', { ...ENV, FUSHI_SESSION_SCHEDULER: '', CLAUDE_CODE_REMOTE: 'true' });
  assert.match(alone, /Cloud pools: claude\./, diagnostic());
  assert.doesNotMatch(alone, /shared mode/);
  const relayed = run('start.sh', 'claude', { ...ENV, FUSHI_SESSION_SCHEDULER: 'shared', CLAUDE_CODE_REMOTE: 'true' });
  assert.match(relayed, /Cloud pools: shared\./, diagnostic());
  assert.match(relayed, /Ignored in shared mode.*FUSHI_CLOUD_FIRE_URL/);
  assert.doesNotMatch(relayed, /secret-token|private-trigger/);
  // A mailbox that is not attached to the session is said in the session, with
  // what to do about it, and the same script picks it up once it is attached.
  const unattached = run('start.sh', 'claude', { ...ENV, FUSHI_SESSION_SCHEDULER: 'shared', CLAUDE_CODE_REMOTE: 'true',
    FUSHI_CLOUD_BOX: 'https://github.com/me/absent.git' });
  assert.match(unattached, /Cloud pools: none \(local only\)\./, diagnostic());
  assert.match(unattached, /shared mailbox me\/absent cannot be read/);
  assert.doesNotMatch(unattached, /secret-token|private-trigger/);
  const again = run('start.sh', 'claude', { ...ENV, FUSHI_SESSION_SCHEDULER: 'shared', CLAUDE_CODE_REMOTE: 'true' }, '');
  assert.match(again, /Cloud pools: shared\./, diagnostic());
  assert.doesNotMatch(again, /cannot be read/);
  rmSync(dart);
  const failed = JSON.parse(run('start.sh', 'codex', CODEX)).hookSpecificOutput.additionalContext;
  assert.match(failed, /could not activate/);
  assert.ok(!existsSync(sessionFile(home)));
});
