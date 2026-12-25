// tool/cloud_session/session.mjs: a cloud session that writes code uses the scheduler. Here, not beside it: CI runs
// tool/claude_hooks/*.test.mjs.

import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

import { ALLOWED, checkouts, cloudConfig, deskFor, withSession } from '../cloud_session/session.mjs';

const SESSION = fileURLToPath(new URL('../cloud_session/session.mjs', import.meta.url));
const ENV = {
  FUSHI_CLOUD_BOX: 'https://github.com/me/box.git',
  FUSHI_CLOUD_FIRE_URL: 'https://api.anthropic.com/v1/claude_code/routines/trig_1/fire',
  FUSHI_CLOUD_TOKEN: 'secret-token',
};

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
});

test('配置：缺一项就说缺什么；分片不归它跑，活值得才叫机器', () => {
  const at = { desk: 'd20261225xabcdef01', box: 'b', tokenFile: '/t' };
  assert.match(cloudConfig({ ...ENV, FUSHI_CLOUD_TOKEN: ' ' }, at).why, /FUSHI_CLOUD_TOKEN$/);
  assert.match(cloudConfig({ ...ENV, FUSHI_CLOUD_MACHINES: '17' }, at).why, /1\.\.16/);
  const { config } = cloudConfig(ENV, at);
  assert.deepEqual(
    [config.machines, config.countForCi, config.sparing, config.desk],
    [4, false, true, at.desk],
  );
  assert.ok(!JSON.stringify(config).includes('secret-token'), '令牌只在它自己的文件里');
});

test('信箱里的位置：几天内沿用，旧了或不认识就换新的', () => {
  const now = new Date('2026-12-25T03:00:00Z');
  assert.equal(deskFor(undefined, now, '01234567'), 'd20261225x01234567');
  assert.equal(deskFor('d20261223xabcdef01', now, '01234567'), 'd20261223xabcdef01');
  assert.equal(deskFor('d20261221xabcdef01', now, '01234567'), 'd20261225x01234567');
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
      env: {
        ...process.env,
        FUSHI_CLOUD_MACHINES: undefined,
        ...env,
        HOME: home,
        USERPROFILE: home,
        CLAUDE_PROJECT_DIR: path.join(dir, 'work', 'fushi-layout'),
      },
    });
  const said = Object.fromEntries(run(ENV).trim().split('\n').map((l) => l.split(/=(.*)/).slice(0, 2)));
  assert.equal(path.resolve(said.FUSHI_SESSION_CHECKOUT), path.resolve(path.dirname(SESSION), '..', '..'));
  const cloud = path.join(path.dirname(said.FUSHI_DIST_CONFIG), 'cloud.local.json');
  const config = JSON.parse(readFileSync(cloud, 'utf8'));
  assert.equal(config.box, proxied);
  assert.equal(readFileSync(config.tokenFile, 'utf8'), 'secret-token');
  run(ENV);
  assert.equal(JSON.parse(readFileSync(cloud, 'utf8')).desk, config.desk, '同一会话再开始，还是同一个位置');
  writeFileSync(cloud, '{');
  run({ ...ENV, FUSHI_CLOUD_TOKEN: '' });
  assert.equal(readFileSync(cloud, 'utf8'), '{}\n', '没配好就只在本机跑');
});
