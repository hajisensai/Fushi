// node --test tool/ci_queue.test.mjs（ci-config-gate.yml 跑）
import assert from 'node:assert/strict';
import { test } from 'node:test';

import { FINE_MS, FORCE_MS, KEPT, LONG_MS, channelOf, look, staleReleases, staleRuns, sweep, SHIPPED_MS } from './ci_queue.mjs';

const OWN = { full_name: 'o/r' };
let id = 0;
const run = (over) => ({
  id: id += 1, status: 'queued', event: 'pull_request', head_branch: 'claude/a', head_sha: 'a1', head_repository: OWN,
  path: '.github/workflows/main.yml', name: 'W', created_at: new Date(id * 1000).toISOString(), ...over,
});
const push = (over) => run({ event: 'push', head_branch: 'develop', path: '.github/workflows/history-guard.yml', ...over });
const pull = (ref, sha, repo = OWN) => ({ head: { ref, sha, repo } });
const gone = (runs, pulls) => staleRuns(runs, pulls).map(({ run: r }) => r.id);

test('PR 关了的撤，开着的留；同名分支按仓库分', () => {
  const open = run();
  const merged = run({ head_branch: 'claude/b', status: 'in_progress' });
  const fork = run({ head_repository: { full_name: 'fork/r' } });
  const cleanup = run({ head_branch: 'claude/b', path: KEPT[0] });
  const deleted = run({ head_repository: null });
  assert.deepEqual(gone([open, merged, fork, cleanup, deleted], [pull('claude/a', 'a1')]), [merged.id, fork.id, deleted.id]);
});

test('旧提交的 run：看得见新提交的那条才撤', () => {
  const old = run();
  const next = run({ head_sha: 'a2' });
  assert.deepEqual(gone([old, next], [pull('claude/a', 'a2')]), [old.id]);
  // 列表还没跟上：a2 已经推了，PR 接口说的还是 a1。
  assert.deepEqual(gone([next], [pull('claude/a', 'a1')]), []);
  // 别的 workflow 有新的，不代表这一条被取代了。
  assert.deepEqual(gone([old, run({ head_sha: 'a2', path: 'other.yml' })], [pull('claude/a', 'a2')]), []);
});

test('develop：每条 workflow 留最早和最新的，在跑的和别的分支不碰', () => {
  const running = push({ status: 'in_progress' });
  const waiting = [push(), push(), push({ status: 'pending' }), push({ status: 'pending' })];
  const other = [push({ path: 'x.yml' }), push({ path: 'x.yml' })];
  const main = [1, 2, 3].map(() => push({ head_branch: 'main' }));
  const manual = [1, 2, 3].map(() => push({ event: 'workflow_dispatch' }));
  assert.deepEqual(gone([running, ...waiting.toReversed(), ...other, ...main, ...manual], []), [waiting[1].id, waiting[2].id]);
});

test('连续合入时最早的那条一直留着', () => {
  let queue = [push()];
  const first = queue[0].id;
  for (let i = 0; i < 20; i += 1) {
    queue.push(push());
    const cut = new Set(gone(queue, []));
    queue = queue.filter((r) => !cut.has(r.id));
  }
  assert.equal(queue.length, 2);
  assert.equal(queue[0].id, first);
});

test('还要的等太久：从第一次看见算起，等自己组里前一条的不算，好了才结束', () => {
  const a = run();
  const b = run({ status: 'pending' });
  let memo = look(null, [a, b], 0);
  memo = look(memo, [a, b], LONG_MS - 1);
  assert.deepEqual(memo.episodes, []);
  memo = look(memo, [a, b], LONG_MS);
  assert.deepEqual(memo.episodes, [{ rule: 'actions-backlog', target: 'github', sinceMs: 0, lastMs: LONG_MS, count: 1, facts: { minutes: 40 } }]);
  // 轮到的轮到了，另一条还等着、没到阈值但也不短：同一段。
  const c = run();
  memo = look(memo, [a, c], LONG_MS + 1);
  memo = look(memo, [c], LONG_MS + 1 + FINE_MS);
  assert.equal(memo.episodes.length, 1);
  assert.equal(memo.episodes[0].endedMs, undefined);
  memo = look(memo, [run()], LONG_MS * 2);
  assert.equal(memo.episodes[0].endedMs, LONG_MS * 2);
  memo = look(memo, [], LONG_MS * 3);
  assert.equal(memo.episodes.length, 1);
});

/** 假的 gh：答列表，记下写请求。 */
function fake({ runs, pulls, tags = [], refuse = () => false }) {
  const wrote = [];
  return { wrote, ask: async (args) => {
    if (args[0] === '-X') {
      wrote.push(args[2].split('/').slice(-2).join('/'));
      if (refuse(args[2])) throw new Error('403');
      return '';
    }
    const url = new URL(args[0], 'https://x.test/');
    if (url.pathname.includes('/matching-refs/')) return JSON.stringify(tags.map((name) => ({ ref: `refs/tags/${name}` })));
    if (url.pathname.endsWith('/pulls')) {
      if (!pulls) throw new Error('502');
      return JSON.stringify(pulls);
    }
    const at = 100 * (Number(url.searchParams.get('page')) - 1);
    return JSON.stringify({ workflow_runs: runs.filter((r) => r.status === url.searchParams.get('status')).slice(at, at + 100) });
  } };
}
const pause = async () => {};

test('撤掉没人要的；普通 cancel 停不下的下一次强制；没撤成的说出来', async () => {
  const stuck = run({ head_branch: 'gone', status: 'in_progress' });
  const kept = run();
  const gh = fake({ runs: [stuck, kept], pulls: [pull('claude/a', 'a1')] });
  const one = await sweep(null, { ...gh, now: 0, pause });
  assert.deepEqual(gh.wrote, [`${stuck.id}/cancel`]);
  assert.match(one.said, /撤掉：PR 已经关了 1 条/);
  assert.equal(one.quiet, false);
  const two = await sweep(one.memo, { ...gh, now: FORCE_MS, pause });
  assert.equal(gh.wrote.at(-1), `${stuck.id}/force-cancel`);
  assert.deepEqual(Object.keys(two.memo.seen), [`${kept.id}`]);
  const denied = await sweep(null, { ...fake({ runs: [stuck], pulls: [], refuse: () => true }), now: 0, pause });
  assert.match(denied.said, /没撤成 1 条/);
  const calm = await sweep(null, { ...fake({ runs: [kept], pulls: [pull('claude/a', 'a1')] }), now: 0, pause });
  assert.equal(calm.quiet, true);
});

test('翻完每一页；干跑不写', async () => {
  const runs = Array.from({ length: 230 }, () => run({ head_branch: 'gone' }));
  const gh = fake({ runs, pulls: [] });
  const { said } = await sweep(null, { ...gh, now: 0, pause, dryRun: true });
  assert.deepEqual(gh.wrote, []);
  assert.match(said, /会撤：PR 已经关了 200 条/);
  assert.match(said, /等机器 0 条/);
});

test('列不出开着的 PR 就一条都不动', async () => {
  const gh = fake({ runs: [run()], pulls: null });
  await assert.rejects(sweep(null, { ...gh, now: 0, pause }));
  assert.deepEqual(gh.wrote, []);
});

const RELEASE = '.github/workflows/release.yml';
const DESKTOP = '.github/workflows/release-desktop.yml';
const release = (over) => run({ event: 'workflow_dispatch', head_branch: 'develop', path: RELEASE, display_title: 'Release beta', ...over });

const at = (ms) => new Date(ms).toISOString();
const NOW = 1e12;
/** 等了两分钟还没领到机器的 job。 */
const starved = { name: 'build (combined) / build', status: 'queued', conclusion: null, created_at: at(NOW - 120_000) };

/** 提交是一条直线 c1 < c2 < …；[jobs]：run 编号 → job，没写的手动发版轮都在等机器；[gate]：过了发包门的提交。 */
function github(runs, { jobs = {}, gate = [], broken = '' } = {}) {
  return async ([route]) => {
    if (broken && route.includes(broken)) throw new Error('502');
    const url = new URL(route, 'https://x.test/');
    let m;
    if ((m = /compare\/c(\d+)\.\.\.c(\d+)/.exec(route))) return JSON.stringify({ status: Number(m[2]) < Number(m[1]) ? 'behind' : m[1] === m[2] ? 'identical' : 'ahead' });
    if ((m = /commits\/(c\d+)\/status/.exec(route))) return JSON.stringify({ statuses: gate.includes(m[1]) ? [{ context: 'release-gate', state: 'success' }] : [] });
    if ((m = /runs\/(\d+)\/jobs/.exec(route))) {
      const its = jobs[m[1]] ?? (runs.find((r) => `${r.id}` === m[1])?.event === 'workflow_dispatch' ? [starved] : []);
      return JSON.stringify({ jobs: url.searchParams.get('page') === '1' ? its : [] });
    }
    assert.match(route, /workflows\/release\.yml\/runs/);
    const sha = url.searchParams.get('head_sha');
    return JSON.stringify({ workflow_runs: runs.filter((r) => r.path === RELEASE && r.head_sha === sha) });
  };
}
const yielded = async (runs, facts) => (await staleReleases(runs, github(runs, facts), NOW)).map(({ run: r }) => r.id);
const red = [{ name: 'tests (3)', status: 'completed', conclusion: 'failure' }, { name: 'tests (4)', status: 'in_progress', conclusion: null }];

test('手动发版在等机器：更旧提交的 push 轮让开，同一提交和更新的留着', async () => {
  const old = [RELEASE, DESKTOP].map((path) => push({ path, head_sha: 'c1', status: 'in_progress' }));
  const same = push({ path: RELEASE, head_sha: 'c2', status: 'in_progress' });
  const newer = push({ path: RELEASE, head_sha: 'c3' });
  const other = [push({ head_sha: 'c1' }), push({ path: RELEASE, head_sha: 'c1', head_branch: 'main' })];
  const runs = [...old, same, newer, ...other, release({ head_sha: 'c2' })];
  assert.deepEqual(await yielded(runs), old.map((r) => r.id));
  // 没有手动发版在跑，就什么都不让。
  assert.deepEqual(await yielded(runs.slice(0, -1)), []);
  // 只构建、只传 TestFlight、调试版、release 事件都不算发版。
  for (const over of [{ display_title: 'Build only beta' }, { display_title: 'Release debug' }, { event: 'release' }]) {
    assert.deepEqual(await yielded([...old, release({ head_sha: 'c2', ...over })]), []);
  }
});

test('手动发版不缺机器就什么都不撤', async () => {
  const old = push({ path: RELEASE, head_sha: 'c1', status: 'in_progress' });
  const next = release({ head_sha: 'c2', status: 'in_progress' });
  for (const its of [
    [],
    [{ ...starved, status: 'in_progress' }],
    [{ ...starved, status: 'completed', conclusion: 'success' }],
    [{ ...starved, created_at: at(NOW - 5_000) }],
  ]) assert.deepEqual(await yielded([old, next], { jobs: { [next.id]: its } }), []);
  // 测试已经红了、反正发不出去的那一轮在等，也不算。
  assert.deepEqual(await yielded([old, next], { jobs: { [next.id]: [...red, starved] } }), []);
});

test('正在发布、传 TestFlight，或正排队等着发的那一轮不撤；发完的不算', async () => {
  const old = push({ path: RELEASE, head_sha: 'c1', status: 'in_progress' });
  const runs = [old, release({ head_sha: 'c2' })];
  for (const name of ['publish', 'testflight', 'publish-android', 'mark-publishable']) {
    for (const status of ['in_progress', 'queued']) {
      assert.deepEqual(await yielded(runs, { jobs: { [old.id]: [{ name, status }] } }), [], `${name} ${status}`);
    }
  }
  assert.deepEqual(await yielded(runs, { jobs: { [old.id]: [{ name: 'testflight', status: 'completed', conclusion: 'success' }] } }), [old.id]);
});

test('旧的手动轮：发包门红了、同通道有更新提交的才撤', async () => {
  const old = release({ head_sha: 'c1', status: 'in_progress' });
  const next = release({ head_sha: 'c2' });
  const facts = { jobs: { [old.id]: red } };
  assert.deepEqual(await yielded([old, next], facts), [old.id]);
  assert.deepEqual(await yielded([old, next]), [], '还没红');
  assert.deepEqual(await yielded([old, next], { ...facts, gate: ['c1'] }), [], '门已经过了');
  assert.deepEqual(await yielded([old, release({ head_sha: 'c2', display_title: 'Release formal' })], facts), [], '别的通道');
  assert.deepEqual(await yielded([old, release({ head_sha: 'c0' })], facts), [], '更旧提交的发版赶不走更新的');
});

test('别的发版在等机器：测试红了的那个提交的手动桌面轮就停；还有一轮可能会绿就等它', async () => {
  const android = release({ head_sha: 'c3', status: 'in_progress' });
  const desktop = release({ head_sha: 'c3', path: DESKTOP, status: 'in_progress' });
  const waits = release({ head_sha: 'c2', display_title: 'Release formal' });
  const facts = { jobs: { [android.id]: red } };
  assert.deepEqual(await yielded([android, desktop, waits], facts), [desktop.id]);
  assert.deepEqual(await yielded([android, desktop], facts), [], '没有别人在等');
  assert.deepEqual(await yielded([android, desktop, waits, push({ path: RELEASE, head_sha: 'c3', status: 'in_progress' })], facts), []);
});

test('问不清楚就不撤', async () => {
  const old = release({ head_sha: 'c1', status: 'in_progress' });
  const runs = [old, push({ path: RELEASE, head_sha: 'c1' }), release({ head_sha: 'c2' })];
  for (const broken of ['compare', 'jobs']) assert.deepEqual(await yielded(runs, { jobs: { [old.id]: red }, broken }), []);
  assert.equal(channelOf(push({ display_title: 'Release beta' })), undefined);
});

test('sweep 真的撤它', async () => {
  const old = push({ path: RELEASE, head_sha: 'c1', status: 'in_progress' });
  const runs = [old, release({ head_sha: 'c2' })];
  const wrote = [];
  const answer = github(runs);
  const ask = async (args) => {
    if (args[0] === '-X') return wrote.push(args[2]), '';
    if (args[0].includes('/pulls?') || args[0].includes('matching-refs')) return '[]';
    if (args[0].includes('actions/runs?')) {
      const status = new URL(args[0], 'https://x.test/').searchParams.get('status');
      return JSON.stringify({ workflow_runs: runs.filter((r) => r.status === status) });
    }
    return answer(args);
  };
  const { said } = await sweep(null, { ask, now: NOW, pause: async () => {} });
  assert.deepEqual(wrote.map((w) => w.split('/').slice(-2).join('/')), [`${old.id}/cancel`]);
  assert.match(said, /给更新提交的手动发版让机器/);
});

test('发版用的临时标签：没有未完的 run 满半小时才删，怎么结束的都删', async () => {
  const live = release({ head_branch: 'ship-b', head_sha: 'c2', status: 'in_progress' });
  const facts = { runs: [live], pulls: [], tags: ['ship-a', 'ship-b'] };
  const first = fake(facts);
  const one = await sweep(null, { ...first, now: NOW, pause });
  assert.deepEqual(first.wrote, []);
  assert.deepEqual(one.memo.tags, { 'ship-a': NOW });
  const later = fake(facts);
  const two = await sweep(one.memo, { ...later, now: NOW + SHIPPED_MS, pause });
  assert.deepEqual(later.wrote, ['tags/ship-a']);
  assert.match(two.said, /用完的发版标签 1 条/);
  assert.deepEqual(two.memo.tags, {});
  // 删不掉就下一次再删。
  const denied = await sweep(one.memo, { ...fake({ ...facts, refuse: () => true }), now: NOW + SHIPPED_MS, pause });
  assert.match(denied.said, /没撤成 1 条/);
  assert.deepEqual(denied.memo.tags, { 'ship-a': NOW });
});
