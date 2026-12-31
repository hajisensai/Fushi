// Real Windows PowerShell, isolated state, no network and no real configuration.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const script = fileURLToPath(new URL('../cloud_session/claude_accounts.ps1', import.meta.url));
const trigger = (id) => 'https://api.anthropic.com/v1/claude_code/routines/' + id + '/fire';
const win = process.platform === 'win32';
const read = (file) => readFileSync(file, 'utf8');
const settings = (file) => JSON.parse(read(file));

for (const shell of ['powershell.exe', 'pwsh.exe']) {
  test(shell + ' 账号配置仅操作临时文件，轮换不丢设置，失败不覆盖', { skip: !win }, (t) => {
    const dir = mkdtempSync(path.join(os.tmpdir(), 'cloud accounts '));
    t.after(() => rmSync(dir, { recursive: true, force: true }));
    const env = {
      SystemRoot: process.env.SystemRoot,
      PATH: process.env.PATH,
      ComSpec: process.env.ComSpec,
      TEMP: dir, TMP: dir, HOME: dir, USERPROFILE: dir, LOCALAPPDATA: dir, APPDATA: dir,
      FUSHI_DIST_CONFIG: path.join(dir, 'workers.local.json'),
    };
    const run = (file, args = []) => spawnSync(shell, ['-NoLogo', '-NoProfile', '-NonInteractive', '-File', file, ...args],
      { cwd: dir, env, windowsHide: true, encoding: 'utf8', timeout: 25000 });
    const config = path.join(dir, 'cloud.local.json');
    const primary = path.join(dir, 'old one.token');
    const initial = {
      machines: 11, box: 'private-mailbox', sessionBox: 'private-session', sparing: true,
      countForCi: false, repos: { original: 'private-path', nested: ['中', { value: 'private-field' }] },
      fireUrl: trigger('original_private'), tokenFile: primary,
    };
    writeFileSync(primary, 'old-placeholder');
    writeFileSync(config, JSON.stringify(initial));
    const status = run(script);
    if (shell === 'pwsh.exe' && status.error?.code === 'ENOENT') return t.skip('PowerShell 7 not installed');
    function checked(p, ok = true) {
      assert.ifError(p.error);
      const output = p.stdout + p.stderr;
      assert.doesNotMatch(output, /https?:|placeholder|private-|\.token|[a-z]:[\\/]|\.ps1:/i);
      assert.equal(p.status === 0, ok, output);
      return output;
    }
    assert.match(checked(status), /账号 1\s+已配置 是\s+令牌文件可读 是/);
    assert.match(status.stdout, /账号 2\s+已配置 否/);
    assert.equal(read(config), JSON.stringify(initial));
    assert.deepEqual([...readFileSync(script).subarray(0, 3)], [0xef, 0xbb, 0xbf]);

    // Override the prompts only. Both the UI and the normal -File form still load
    // the same production .ps1 through PowerShell's normal execution policy.
    const prompt = path.join(dir, 'prompt.ps1');
    writeFileSync(prompt, [
      'param([string]$Script, [string]$Id, [int]$Number = 0)',
      "$ErrorActionPreference = 'Stop'",
      'function Read-Host([string]$Prompt, [switch]$AsSecureString) {',
      "  if (!$AsSecureString) { return 'https://api.anthropic.com/v1/claude_code/routines/' + $Id + '/fire' }",
      '  $value = [Security.SecureString]::new()',
      '  foreach ($ch in ("placeholder-" + $Id).ToCharArray()) { $value.AppendChar($ch) }',
      '  return $value',
      '}',
      'if ($Number) { & $Script -Update $Number } else { & $Script -Add }',
      'exit $LASTEXITCODE',
    ].join('\r\n'));
    assert.match(checked(run(prompt, [script, 'second_private'])), /已新增 Claude 账号 2/);
    const { accounts, ...rest } = settings(config);
    assert.deepEqual(rest, initial);
    assert.equal(accounts.length, 1);
    const saved = accounts[0].tokenFile;
    assert.equal(accounts[0].fireUrl, trigger('second_private'));
    assert.ok(path.resolve(saved).startsWith(path.resolve(dir) + path.sep));
    assert.equal(read(saved), 'placeholder-second_private');
    assert.equal(read(primary), 'old-placeholder');
    assert.ok(!read(config).includes('placeholder'));
    assert.match(checked(run(script, ['-List', '-Config', config])), /账号 2\s+已配置 是\s+令牌文件可读 是/);

    const fail = (args) => {
      const before = read(config);
      checked(run(script, args), false);
      assert.equal(read(config), before);
    };
    const pair = (url, file) => ['-FireUrl', url, '-TokenFile', file];
    fail(['-Add', ...pair(trigger('original_private'), saved)]);
    fail(['-Add', ...pair(trigger('different'), saved.replaceAll('\\', '/').toUpperCase())]);
    fail(['-Update', '0', ...pair(trigger('different'), saved)]);
    fail(['-Update', '3', ...pair(trigger('different'), saved)]);
    fail(['-Update', '2', ...pair(trigger('different') + '?query', saved)]);
    fail(['-Update', '2', ...pair(trigger('different').replace('anthropic.com', 'example.invalid'), saved)]);
    const repo = path.join(dir, 'checkout');
    mkdirSync(repo);
    writeFileSync(path.join(repo, '.git'), 'gitdir: ../placeholder');
    const inside = path.join(repo, 'bad.token');
    writeFileSync(inside, 'placeholder');
    fail(['-Update', '2', ...pair(trigger('different'), inside)]);
    const alternate = path.join(dir, 'alternate.json');
    writeFileSync(alternate, JSON.stringify(initial));
    const add = ['-Config', alternate, '-Add', ...pair(trigger('other_id'), saved)];
    assert.match(checked(run(script, add)), /已新增 Claude 账号 2/);
    const once = read(alternate);
    checked(run(script, add), false);
    assert.equal(read(alternate), once);
    assert.deepEqual(settings(alternate), { ...initial, accounts: [{ fireUrl: trigger('other_id'), tokenFile: saved }] });
    assert.deepEqual(settings(config), { ...initial, accounts });
    assert.ok(!existsSync(alternate + '.lock'));
    // A second editor holds the write lock. No half-written credential is left behind.
    const names = () => readdirSync(path.dirname(saved)).sort();
    const beforeLock = names();
    writeFileSync(config + '.lock', 'held');
    const beforeFailure = read(config);
    checked(run(prompt, [script, 'blocked']), false);
    assert.equal(read(config), beforeFailure);
    assert.deepEqual(names(), beforeLock);
    assert.equal(read(config + '.lock'), 'held');
    rmSync(config + '.lock');

    accounts[0].extra = 'private-field';
    writeFileSync(config, JSON.stringify({ ...initial, accounts }));
    assert.match(checked(run(script, ['-Config', config, '-Update', '2',
      ...pair(trigger('renewed'), saved)])), /已更新 Claude 账号 2/);
    assert.deepEqual(settings(config), { ...initial, accounts: [{ ...accounts[0], fireUrl: trigger('renewed') }] });
    assert.match(checked(run(prompt, [script, 'first_renewed', '1'])), /已更新 Claude 账号 1/);
    assert.equal(settings(config).fireUrl, trigger('first_renewed'));
    assert.equal(read(primary), 'old-placeholder');
    assert.equal(settings(config).accounts.length, 1);
    assert.equal(settings(config).accounts[0].extra, 'private-field');

    const good = read(config);
    assert.ok(!existsSync(config + '.lock'));
    for (const broken of [good + ' // private-field', good + '\nother', '{ "secret":"private-field"']) {
      writeFileSync(config, broken);
      fail(['-Update', '2', ...pair(trigger('new'), saved)]);
    }
    assert.ok(!existsSync(config + '.lock'));
  });
}
