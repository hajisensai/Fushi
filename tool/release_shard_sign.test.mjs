// 发包全量的签名分片（release_shard_sign.mjs）。钥匙全是现场生成的临时钥匙；固定向量用的是
// RFC 8032 §7.1 TEST 1 公开的那把。
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createPrivateKey, generateKeyPairSync, sign } from 'node:crypto';
import {
  chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { afterEach, test } from 'node:test';
import { fileURLToPath } from 'node:url';

import {
  claimsIn, keygen, messageOf, notGreen, parsePublicKey, provenShards, publicLine, PUBLIC_KEY_FILE,
  signShard, suitesDigest,
} from './release_shard_sign.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const script = join(here, 'release_shard_sign.mjs');
const posix = process.platform !== 'win32';
const dirs = [];
const temp = () => {
  const d = mkdtempSync(join(tmpdir(), 'shard-sign-'));
  dirs.push(d);
  return d;
};
afterEach(() => dirs.splice(0).forEach((d) => rmSync(d, { recursive: true, force: true })));

const REPO = 'o/r';
const SHA = 'a'.repeat(40);
const SHARDS = [['test/a_test.dart'], ['test/b_test.dart', 'test/é_test.dart'], ['test/c_test.dart']];
const TIMINGS = Buffer.from('{"suites": {"test/a_test.dart": 1}}\n');
const TABLE = '4242';
const green = (index, over = {}) => ({
  commit: SHA, exitCode: 0, ran: 7, passed: SHARDS[index], ...over,
});
const { privateKey: key } = generateKeyPairSync('ed25519');
const signed = (index, over = {}) => signShard({
  key, repo: REPO, commit: SHA, index, total: 3, shards: SHARDS, timings: TIMINGS, table: TABLE,
  evidence: green(index, { commit: over.commit ?? SHA }), ...over,
});
const status = (s, over = {}) => ({ state: 'success', ...s, ...over });
const proven = (statuses, over = {}) => provenShards({
  key: parsePublicKey(publicLine(key)), repo: REPO, commit: SHA, total: 3, shards: SHARDS,
  timings: TIMINGS, claims: claimsIn(statuses, 3), ...over,
});

test('固定向量：签名的字节与签名都不许变', () => {
  const rfc = createPrivateKey({
    key: Buffer.from(`302e020100300506032b657004220420${'9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60'}`, 'hex'),
    format: 'der', type: 'pkcs8',
  });
  assert.equal(publicLine(rfc), 'ed25519 11qYAYKxCrfVS/7TyWQHOg7hcvPapiMlrwIaaPcHURo=');
  const suites = suitesDigest(SHARDS, 3);
  const message = messageOf({ repo: 'O/R', commit: SHA, index: 1, total: 3, suites, timings: 'b'.repeat(64) });
  assert.equal(
    message.toString('latin1'),
    'fushi-release-shard-v1\nrepo=o/r\n'
      + 'commit=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nshard=1/3\n'
      + 'suites=9c2f5ebd46e1114513a70e2899ead16be4c88c65e90a963fddd91e0560724170\n'
      + 'timings=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n',
  );
  assert.equal(sign(null, message, rfc).toString('base64url'), '3TXT8gN89You0TT-V-4YeJi4e5v3vxwZp9l6zWCiZHe6oxgt_BHuvIBa7fbcNW2SNTGvLDzvGvfpiT5T0Ul_Cg');
});

test('字段不合法就不签：没有两种读法的字节', () => {
  const ok = { repo: REPO, commit: SHA, index: 0, total: 3, suites: 'b'.repeat(64), timings: 'c'.repeat(64) };
  for (const bad of [
    { repo: 'o/r\ncommit=x' }, { repo: 'o' }, { commit: 'a'.repeat(39) }, { commit: 'A'.repeat(40) },
    { index: 3 }, { index: -1 }, { index: 0.5 }, { index: NaN }, { total: 0 }, { suites: '' }, { timings: undefined },
  ]) assert.throws(() => messageOf({ ...ok, ...bad }), JSON.stringify(bad));
  assert.throws(() => suitesDigest([['test/a_test.dart\n[1]']], 1));
  assert.throws(() => suitesDigest([[]], 1));
  assert.throws(() => suitesDigest(SHARDS, 4));
});

test('签了就认，状态描述放得下', () => {
  const s = signed(1);
  assert.equal(s.context, 'release-shards/1-of-3');
  assert.ok(s.description.length <= 140);
  assert.deepEqual(proven([status(s), status(signed(0)), status(s)]), [0, 1]);
});

test('反例：换了任何一样都不认', () => {
  const s = status(signed(1));
  const { privateKey: other } = generateKeyPairSync('ed25519');
  const cut = s.description.slice(0, -1);
  const cases = {
    换提交: [[s], { commit: 'b'.repeat(40) }],
    换仓库: [[s], { repo: 'o/other' }],
    换片号: [[{ ...s, context: 'release-shards/2-of-3' }]],
    换片数: [[{ ...s, context: 'release-shards/1-of-4' }]],
    换清单: [[s], { shards: [SHARDS[0], ['test/b_test.dart'], ['test/c_test.dart', 'test/é_test.dart']] }],
    换别片的清单: [[s], { shards: [['test/z_test.dart'], SHARDS[1], SHARDS[2]] }],
    换耗时表: [[s], { timings: Buffer.from('{}') }],
    换公钥: [[s], { key: parsePublicKey(publicLine(other)) }],
    别的钥匙签的: [[status(signed(1, { key: other }))]],
    截断签名: [[{ ...s, description: cut }]],
    截断后补齐: [[{ ...s, description: `${cut.slice(0, -1)}AA` }]],
    旧格式: [[{ ...s, description: s.description.replace('v1', 'v0') }]],
    无签名: [[{ ...s, description: `v1 table=${TABLE}` }]],
    别人写的单元状态: [[{ ...s, description: 'digest=0123456789abcdef table=checked-in local ok' }]],
    后面多东西: [[{ ...s, description: `${s.description} x` }]],
    缺描述: [[{ ...s, description: null }]],
    不是成功: [[{ ...s, state: 'pending' }]],
    片号写法不同: [[{ ...s, context: 'release-shards/01-of-3' }]],
    空: [[null, {}]],
  };
  for (const [name, [statuses, over]] of Object.entries(cases)) {
    assert.deepEqual(proven(statuses, over), [], name);
  }
});

test('只签看清楚是绿的', () => {
  for (const [name, over] of Object.entries({
    红: { exitCode: 1 },
    没有退出码: { exitCode: undefined },
    零执行: { ran: 0 },
    不知道跑了几条: { ran: undefined },
    快照是别的提交: { commit: 'b'.repeat(40) },
    少一份: { passed: ['test/b_test.dart'] },
    多一份: { passed: [...SHARDS[1], 'test/a_test.dart'] },
    没有清单: { passed: undefined },
  })) {
    assert.ok(notGreen(green(1, over), SHA, SHARDS[1]), name);
    assert.throws(() => signed(1, { evidence: green(1, over) }), /not signed/, name);
  }
  assert.ok(notGreen(undefined, SHA, SHARDS[1]));
  assert.throws(() => signed(1, { table: 'checked-in' }));
});

test('公钥文件只认一种写法', () => {
  const line = publicLine(key);
  assert.equal(publicLine(parsePublicKey(`${line}\n`)), line);
  for (const bad of ['', line.slice(0, -2), `${line}\n${line}`, line.replace('ed25519', 'rsa')]) {
    assert.throws(() => parsePublicKey(bad));
  }
});

test('生成钥匙：只打印公钥，只有本人可读，不覆盖；会话、CI、云机、仓库里都不生成', () => {
  const path = join(temp(), 'k', 'key.pem');
  const env = { FUSHI_RELEASE_SHARD_KEY_FILE: path };
  const line = keygen({ env });
  parsePublicKey(line);
  assert.equal(publicLine(createPrivateKey(readFileSync(path))), line);
  assert.ok(!existsSync(`${path}.new`));
  if (posix) {
    assert.equal(statSync(path).mode & 0o777, 0o600);
    assert.equal(statSync(dirname(path)).mode & 0o777, 0o700);
  }
  assert.throws(() => keygen({ env }), /already/);
  assert.equal(publicLine(createPrivateKey(readFileSync(path))), line);
  assert.notEqual(keygen({ env, replace: true }), line);
  for (const name of ['CI', 'CLAUDECODE', 'CLAUDE_CODE_REMOTE']) {
    assert.throws(() => keygen({ env: { ...env, [name]: '1' }, replace: true }), /yourself/);
  }
  const repo = temp();
  mkdirSync(join(repo, '.git'));
  assert.throws(() => keygen({ env: { FUSHI_RELEASE_SHARD_KEY_FILE: join(repo, 'x', 'k') } }), /git checkout/);
});

// ---- 命令本身：release.yml 与主人电脑就是这样叫它的 --------------------------

/** 去掉会话 / CI 的标记，临时钥匙才生成得了。 */
const bare = (over) => {
  const env = { ...process.env, ...over };
  for (const n of ['CI', 'GITHUB_ACTIONS', 'CLAUDECODE', 'CLAUDE_CODE_REMOTE', 'CODEX_SANDBOX']) delete env[n];
  return env;
};

/** 一台假的 GitHub 机器：可信检出、被测检出、PATH 里的 gh 与 dart。 */
function hosted({
  statuses, publicKey = publicLine(key), artifact = {}, shards = SHARDS, testedShards = shards,
  gh = '', table = TIMINGS, dart = '',
}) {
  const root = temp();
  const file = (path, text) => {
    mkdirSync(dirname(join(root, path)), { recursive: true });
    writeFileSync(join(root, path), text);
    return join(root, path);
  };
  file('.trusted/tool/x', '');
  cpSync(script, join(root, '.trusted/tool/release_shard_sign.mjs'));
  if (publicKey !== null) file(`.trusted/${PUBLIC_KEY_FILE}`, `${publicKey}\n`);
  file('.trusted/fushi/tool/test_flow/suite_timings_ci.sh', `set -e\n[ "$1" = fetch ]\ncp ${root}/table.json "$3"\n`);
  file('.trusted/fushi/tool/unit_status_ci.dart', JSON.stringify({ digest: 'x', shards }));
  file('fushi/tool/unit_status_ci.dart', JSON.stringify({ digest: 'x', shards: testedShards }));
  // 被测提交里的同名文件谁都不读。
  file(PUBLIC_KEY_FILE, 'ed25519 garbage\n');
  file('table.json', table);
  file('statuses.json', JSON.stringify([statuses]));
  file('artifact.json', JSON.stringify({
    name: 'suite-timings', expired: false,
    workflow_run: { head_branch: 'develop', repository_id: 1, head_repository_id: 1 }, ...artifact,
  }));
  const bin = join(root, 'bin');
  file('bin/gh', `#!/bin/sh\n${gh}\ncase "$2" in\n*/commits/${SHA}/statuses*) cat ${root}/statuses.json;;\n`
    + `*/actions/artifacts/*) cat ${root}/artifact.json;;\n*) exit 1;;\nesac\n`);
  // 真的 dart 会拿这份脚本去分片；假的把它的内容当结果。凭据与输出不许漏给它。
  file('bin/dart', `#!/bin/sh\n${dart}\n[ -z "$GH_TOKEN$GITHUB_OUTPUT" ] || exit 9\ncat "$1"; echo\n`);
  chmodSync(join(bin, 'gh'), 0o755);
  chmodSync(join(bin, 'dart'), 0o755);
  const run = (...args) => {
    const out = file('out', '');
    const r = spawnSync(process.execPath, [join(root, '.trusted/tool/release_shard_sign.mjs'), ...args], {
      cwd: root, encoding: 'utf8',
      env: {
        ...process.env, PATH: `${bin}:${process.env.PATH}`, GH_TOKEN: 't', GITHUB_OUTPUT: out,
        GITHUB_REPOSITORY: REPO, GITHUB_SHA: SHA,
      },
    });
    assert.equal(r.status, 0, r.stderr);
    return readFileSync(out, 'utf8');
  };
  return {
    claims: () => run('claims'),
    verify: () => run('verify', '--total=3', '--tested=.', '--trusted=.trusted'),
  };
}

test('验签：去掉签过的片，全签过就一片单测不剩', { skip: !posix }, () => {
  const one = hosted({ statuses: [status(signed(1))] });
  assert.equal(one.claims(), 'found=true\n');
  assert.equal(one.verify(), `parts=["packages-largest","packages-second","packages-rest","0","2","checks"]\nartifact=${TABLE}\n`);
  assert.equal(
    hosted({ statuses: [0, 1, 2].map((i) => status(signed(i))) }).verify(),
    `parts=["packages-largest","packages-second","packages-rest","checks"]\nartifact=${TABLE}\nunits=none\n`,
  );
});

test('一律照跑（什么都不输出、不报错）：', { skip: !posix }, () => {
  const good = [status(signed(1))];
  const { privateKey: other } = generateKeyPairSync('ed25519');
  for (const [name, over] of Object.entries({
    还没有公钥: { publicKey: null },
    公钥坏了: { publicKey: 'ed25519 xx' },
    换了公钥: { publicKey: publicLine(other) },
    没有状态: { statuses: [] },
    读状态失败: { gh: 'exit 1' },
    状态读出来不是JSON: { gh: 'echo oops; exit 0' },
    无签名的绿: { statuses: [status(signed(1), { description: `v1 table=${TABLE}` })] },
    别的提交签的: { statuses: [status(signed(1, { commit: 'b'.repeat(40) }))] },
    抄到别的片上: { statuses: [status(signed(1), { context: 'release-shards/0-of-3' })] },
    清单变了: { shards: [SHARDS[0], [...SHARDS[1], 'test/new_test.dart'], SHARDS[2]] },
    被测提交分法不同: { testedShards: [SHARDS[1], SHARDS[0], SHARDS[2]] },
    耗时表内容变了: { table: '{"suites": {}}' },
    不是耗时表: { artifact: { name: 'other' } },
    耗时表过期: { artifact: { expired: true } },
    别的分支传的表: { artifact: { workflow_run: { head_branch: 'x', repository_id: 1, head_repository_id: 1 } } },
    fork传的表: { artifact: { workflow_run: { head_branch: 'develop', repository_id: 1, head_repository_id: 2 } } },
    分片算不出来: { dart: 'exit 3' },
  })) {
    assert.equal(hosted({ statuses: good, ...over }).verify(), '', name);
  }
  assert.equal(hosted({ statuses: good, publicKey: null }).claims(), '');
  assert.equal(hosted({ statuses: good, gh: 'exit 1' }).claims(), '');
  assert.equal(hosted({ statuses: [] }).claims(), '');
});

test('签名命令：没开就什么都不签也不报错；开了只签绿的', () => {
  const dir = temp();
  const env = bare({ FUSHI_RELEASE_SHARD_KEY_FILE: join(dir, 'key.pem') });
  const file = (name, data) => {
    writeFileSync(join(dir, name), data);
    return join(dir, name);
  };
  const cli = (...args) => spawnSync(process.execPath, [script, ...args], { encoding: 'utf8', env });
  const ask = (evidence, publicKey) => cli(
    'sign', `--repo=${REPO}`, `--commit=${SHA}`, '--shard=1/3', `--table=${TABLE}`,
    `--partition=${file('p.json', JSON.stringify({ shards: SHARDS }))}`, `--timings=${file('t.json', TIMINGS)}`,
    `--evidence=${file('e.json', JSON.stringify(evidence))}`, `--public-key=${publicKey}`,
  );
  const made = cli('keygen');
  assert.equal(made.status, 0, made.stderr);
  assert.match(made.stdout, /^ed25519 \S{44}\n$/);
  assert.equal(made.stderr, '');
  assert.equal(cli('public').stdout, made.stdout);
  for (const off of [join(dir, 'none.pub'), file('other.pub', publicLine(key))]) {
    const r = ask(green(1), off);
    assert.equal(r.status, 0);
    assert.equal(r.stdout, '');
  }
  const pub = file('develop.pub', made.stdout);
  const ready = (line) => cli('ready', `--public-line=${line}`).stdout.trim();
  assert.equal(ready(made.stdout.trim()), 'ready');
  assert.notEqual(ready(publicLine(key)), 'ready');
  assert.notEqual(ready('ed25519 x'), 'ready');
  const s = JSON.parse(ask(green(1), pub).stdout);
  assert.deepEqual(proven([status(s)], { key: parsePublicKey(made.stdout) }), [1]);
  const red = ask(green(1, { exitCode: 1 }), pub);
  assert.equal(red.status, 1);
  assert.equal(red.stdout, '');
  if (posix) {
    chmodSync(join(dir, 'key.pem'), 0o644);
    assert.notEqual(ask(green(1), pub).status, 0, '别人读得到的钥匙不用');
  }
});
