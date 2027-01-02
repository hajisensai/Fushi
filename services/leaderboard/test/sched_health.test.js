// 调度体检上报：对着真 SQLite（真迁移）跑，断线、并发、恢复、再犯各种情形下，同一个问题只有一条反馈。
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { makeEnv } from './harness.js';
import { DEVELOPER_ROLES } from '../src/roles.js';
import { scanQueue } from '../scripts/feedback_queue.mjs';
import { actionsFileOf, bodyOf, checkReport, lookAtBeat, plain, reconcile, stateDirOf, sweep, throughApi, unsent } from '../scripts/sched_health.mjs';

const REPORTER = 'wBtFO05mSuEKt1Iq';
const MIN = 60_000;
const HOUR = 60 * MIN;
const DAY = 24 * HOUR;
const T0 = Date.UTC(2026, 11, 31, 16);
const A = 'aaaaaaaaaaaa';
const B = 'bbbbbbbbbbbb';

let raw;
let db;
beforeEach(() => {
  raw = makeEnv().DB.raw;
  // 必填列按类型填占位值：账户表以后加列也不用改这里。
  const need = raw.prepare('PRAGMA table_info(accounts)').all()
    .filter((c) => c.notnull && c.dflt_value === null && !['id', 'nickname', 'role'].includes(c.name));
  const names = ['id', 'nickname', 'role', ...need.map((c) => c.name)];
  const values = [REPORTER, 'dev', DEVELOPER_ROLES[0], ...need.map((c) => (/INT/i.test(c.type) ? 0 : c.name))];
  raw.prepare(`INSERT INTO accounts (${names.join(',')}) VALUES (${names.map(() => '?').join(',')})`).run(...values);
  db = { read: (sql) => raw.prepare(sql).all(), write: (sql) => { raw.exec(`BEGIN;${sql}COMMIT;`); } };
});

const episode = (over = {}) => ({ rule: 'push-stuck', target: 'cloud', sinceMs: T0, lastMs: T0, count: 5, facts: { through: 1 }, ...over });
const report = (episodes, over = {}) => ({ v: 1, source: A, scope: 'dev', episodes, ...over });
const put = (episodes, now, over) => reconcile(db, checkReport(report(episodes, over), { now }), now);
const rows = () => raw.prepare('SELECT * FROM feedback ORDER BY rowid').all();
const said = () => raw.prepare('SELECT body, status FROM feedback_messages ORDER BY id').all().map((m) => ({ ...m }));

describe('同一个问题一条反馈', () => {
  it('报一次；还在就原地更新，不发新回复；恢复自动结案', async () => {
    await put([episode()], T0);
    expect(rows()).toHaveLength(1);
    expect(rows()[0]).toMatchObject({ status: 'open', category: 'bug', account_id: REPORTER });
    expect(rows()[0].title).toBe('[调度体检] 往机器推代码快照反复卡死（开发机，cloud）');
    expect(await put([episode()], T0)).toEqual([]);

    expect(await put([episode({ lastMs: T0 + 30 * MIN, count: 20 })], T0 + 30 * MIN)).toEqual([]);
    await put([episode({ lastMs: T0 + 2 * HOUR, count: 141 })], T0 + 2 * HOUR);
    expect(rows()).toHaveLength(1);
    expect(rows()[0].body).toContain('最多同时 141 次');
    expect(rows()[0].updated_at).toBe(T0);
    expect(said()).toEqual([]);

    const over = episode({ lastMs: T0 + 2 * HOUR, endedMs: T0 + 3 * HOUR });
    await put([over], T0 + 3 * HOUR);
    expect(rows()[0].status).toBe('closed');
    expect(said()).toEqual([{ body: '体检不再发现这个问题，自动结案。', status: 'closed' }]);
    expect(await put([over], T0 + 3 * HOUR)).toEqual([]);
  });

  it('断线期间开始又结束的，补记一条已结案的', async () => {
    await put([episode({ endedMs: T0 + HOUR })], T0 + 5 * HOUR);
    expect(rows().map((r) => r.status)).toEqual(['closed']);
    expect(said()).toHaveLength(1);
  });

  it('七天内再犯重开同一条，之后另建一条', async () => {
    await put([episode({ endedMs: T0 + HOUR })], T0 + HOUR);
    await put([episode({ sinceMs: T0 + DAY, lastMs: T0 + DAY })], T0 + DAY);
    expect(rows().map((r) => r.status)).toEqual(['open']);
    await put([episode({ sinceMs: T0 + DAY, lastMs: T0 + DAY, endedMs: T0 + DAY + 1 })], T0 + DAY + 1);
    // 又短短犯了一次：记一笔，不来回开关。
    await put([episode({ sinceMs: T0 + 2 * DAY, lastMs: T0 + 2 * DAY, endedMs: T0 + 2 * DAY + 1 })], T0 + 2 * DAY + 1);
    expect(rows().map((r) => r.status)).toEqual(['closed']);
    expect(rows()[0].body).toContain('累计出现：3 次');
    const later = T0 + 10 * DAY;
    await put([episode({ sinceMs: later, lastMs: later })], later);
    expect(rows().map((r) => r.status)).toEqual(['closed', 'open']);
    expect(rows()[1].body).toContain(`#${rows()[0].id}`);
  });

  it('人工结案的不抢着重开；一天后还坏着才另建；不修的一个月内不再报', async () => {
    await put([episode()], T0);
    raw.prepare("UPDATE feedback SET status = 'resolved', updated_at = ?").run(T0 + HOUR);
    const still = (h) => episode({ lastMs: T0 + h * HOUR });
    await put([still(10)], T0 + 10 * HOUR);
    expect(rows().map((r) => r.status)).toEqual(['resolved']);
    await put([still(30)], T0 + 30 * HOUR);
    expect(rows().map((r) => r.status)).toEqual(['resolved', 'open']);
    raw.prepare("UPDATE feedback SET status = 'wont_fix', updated_at = ? WHERE status = 'open'").run(T0 + 31 * HOUR);
    await put([episode({ sinceMs: T0 + 20 * DAY, lastMs: T0 + 20 * DAY })], T0 + 20 * DAY);
    expect(rows()).toHaveLength(2);
  });

  it('几台会话机器同一个问题：一条，全好了才结案；不再说话的一天后算好', async () => {
    const session = (source) => ({ source, scope: 'session' });
    await put([episode()], T0, session(A));
    await put([episode()], T0 + MIN, session(B));
    expect(rows()).toHaveLength(1);
    expect(rows()[0].body).toContain('（2 台）');
    await put([episode({ endedMs: T0 + HOUR })], T0 + HOUR, session(A));
    expect(rows()[0].status).toBe('open');
    await put([], T0 + 20 * HOUR);
    expect(rows()[0].status).toBe('open');
    await put([], T0 + 25 * HOUR);
    expect(rows()[0].status).toBe('closed');
    // 开发机的是另一条。
    await put([episode()], T0 + 25 * HOUR);
    expect(rows()).toHaveLength(2);
  });

  it('两边同时第一次报：读写交错也只有一条，谁的都不丢', async () => {
    let turn = 0;
    const waits = [];
    // 前两次读凑齐了再一起放行：两边都以为还没有这一条。
    const slow = {
      read: async (sql) => {
        const got = db.read(sql);
        turn += sql.includes('LIMIT 1') ? 1 : 0;
        if (sql.includes('LIMIT 1') && turn <= 2) {
          await new Promise((go) => {
            waits.push(go);
            if (waits.length === 2) waits.forEach((f) => f());
          });
        }
        return got;
      },
      write: db.write,
    };
    const go = (source) => reconcile(slow, checkReport(report([episode()], { source, scope: 'session' }), { now: T0 }), T0);
    await Promise.all([go(A), go(B)]);
    expect(rows()).toHaveLength(1);
    expect(Object.keys(JSON.parse(rows()[0].meta).schedHealth.sources).sort()).toEqual([A, B]);
  });

  it('别人刚改过状态：不覆盖，按新的重算', async () => {
    await put([episode()], T0);
    let raced = false;
    const racy = { read: db.read, write: (sql) => {
      if (!raced) raw.prepare("UPDATE feedback SET status = 'resolved', updated_at = ?").run(T0 + 2 * HOUR);
      raced = true;
      db.write(sql);
    } };
    await reconcile(racy, checkReport(report([episode({ endedMs: T0 + 2 * HOUR })]), { now: T0 + 2 * HOUR }), T0 + 2 * HOUR);
    expect(rows()[0].status).toBe('resolved');
    expect(said()).toEqual([]);
  });

  it('自动结案的不进复核队列；人工结案的照旧进', async () => {
    await put([episode({ endedMs: T0 + 1 })], T0 + 1);
    const count = () => scanQueue((sql) => db.read(sql), new Set()).counts;
    expect(count()).toMatchObject({ total: 1, dismissed: 1, review: 0 });
    raw.exec("UPDATE feedback SET status = 'resolved'");
    expect(count()).toMatchObject({ dismissed: 0, review: 1 });
  });

  it('别人的反馈冒充不了体检条目', async () => {
    await put([episode()], T0);
    raw.exec('UPDATE feedback SET account_id = NULL, submission_hash = NULL');
    await put([episode()], T0 + 1);
    expect(rows()).toHaveLength(2);
  });
});

describe('报告只认得的字段才写', () => {
  it('不认识的问题、范围、字段都扔掉，话里去掉地址和密钥', () => {
    const got = checkReport({ ...report([
      episode({ rule: 'constructor' }), episode({ target: '../x y' }), episode({ sinceMs: 'x' }),
      episode({ facts: { minutes: 3, env: 'SECRET', kind: 'a/b', why: 'https://x.example/t?k=1 refused me@x.example at /home/u/x' }, note: 'hi' }),
    ]), scope: 'elsewhere' }, { now: T0 });
    expect(got).toEqual({ source: A, scope: 'session', episodes: [{ rule: 'push-stuck', target: 'cloud', since: T0, last: T0,
      ended: null, count: 5, facts: { minutes: 3, why: '<url> refused <address> at <path>' } }] });
    expect(checkReport(report([]), { session: true, now: T0 }).scope).toBe('session');
    expect(() => checkReport({ episodes: [] })).toThrow();
    expect(plain('token abcdefghijklmnopqrstuvwxyz C:\\Users\\Some One\\x')).toBe('token <...> <path>');
  });

  it('没来的会话号留下，别的写法一律不收', () => {
    const facts = (sessions) => checkReport(report([
      episode({ rule: 'cloud-no-show', facts: { up: 4, sessions } }),
    ]), { now: T0 }).episodes[0].facts;
    expect(facts('session_1a session_2b')).toEqual({ up: 4, sessions: 'session_1a session_2b' });
    for (const bad of ['', 'https://claude.ai/code/session_1a', 'session_1a; x', 'session_1 session_2 session_3 session_4', 7]) {
      expect(facts(bad)).toEqual({ up: 4 });
    }
  });

  it('来源的编号不写进正文', () => {
    const state = { key: 'dev:cloud-out:cloud', times: 1, sources: { [A]: { since: T0, last: T0, count: 1, facts: { why: 'late' } } } };
    expect(bodyOf(state)).toContain('late');
    expect(bodyOf(state)).not.toContain(A);
  });
});

describe('本机的待发', () => {
  let dir;
  beforeEach(() => { dir = mkdtempSync(join(tmpdir(), 'sched-health-')); });
  afterEach(() => rmSync(dir, { recursive: true, force: true }));
  const health = (over) => writeFileSync(join(dir, 'health.json'), JSON.stringify({
    v: 1, source: A, scope: 'session', atMs: T0, stopped: null, beatLateMs: 10 * MIN, episodes: [], ...over }));
  const deliver = (now) => (r) => reconcile(db, checkReport(r, { now }), now);
  const go = (now, over = {}) => sweep(dir, { now, alive: async () => true, deliver: deliver(now), ...over });

  it('连不上就留着，下次补上；送到过的不再送', async () => {
    health({ episodes: [episode()] });
    const down = async () => { throw new Error('unreachable'); };
    await expect(go(T0, { deliver: down })).rejects.toThrow('unreachable');
    // 还没补上就恢复了：两件事都要补到。
    health({ atMs: T0 + HOUR, episodes: [episode({ endedMs: T0 + HOUR })] });
    await expect(go(T0 + HOUR, { deliver: down })).rejects.toThrow('unreachable');
    expect(rows()).toHaveLength(0);
    expect(await go(T0 + HOUR)).toHaveLength(1);
    expect(rows().map((r) => r.status)).toEqual(['closed']);
    expect(await go(T0 + HOUR, { deliver: down })).toEqual([]);
  });

  it('没有记录、坏掉的记录：什么都不做', async () => {
    expect(await go(T0)).toEqual([]);
    writeFileSync(join(dir, 'health.json'), '{"v":');
    expect(await go(T0)).toEqual([]);
  });

  it('只看不写：--dry-run 不留痕迹', async () => {
    health({ episodes: [episode()] });
    expect(await go(T0, { dryRun: true })).toEqual(['session:push-stuck:cloud']);
    expect(() => readFileSync(join(dir, 'health-sent.json'))).toThrow();
  });

  it('心跳停了：连看两次才报，跳起来就结案；进程没了、好好停下的不算', async () => {
    health({});
    await go(T0 + 11 * MIN);
    expect(rows()).toHaveLength(0);
    await go(T0 + 21 * MIN);
    expect(rows().map((r) => r.status)).toEqual(['open']);
    expect(rows()[0].title).toContain('没有心跳');
    health({ atMs: T0 + 30 * MIN });
    await go(T0 + 31 * MIN);
    expect(rows().map((r) => r.status)).toEqual(['closed']);

    const late = T0 + 5 * HOUR;
    for (const [alive, stopped] of [[false, null], [true, 'idle']]) {
      const memo = {};
      for (let i = 0; i < 3; i += 1) expect(lookAtBeat({ atMs: T0, stopped }, memo, alive, late + i)).toEqual([]);
    }
  });

  it('Actions 排队积压走同一条路：登记一条，好了结案；会话的不报', async () => {
    const actions = (over) => writeFileSync(actionsFileOf(dir), JSON.stringify({ v: 1, episodes: [
      { rule: 'actions-backlog', target: 'github', sinceMs: T0, lastMs: T0 + HOUR, count: 9, facts: { minutes: 60 }, ...over }] }));
    actions();
    health({});
    expect(await go(T0 + MIN)).toEqual([]);
    health({ scope: 'dev', atMs: T0 + HOUR });
    await go(T0 + HOUR);
    expect(rows().map((r) => r.status)).toEqual(['open']);
    expect(rows()[0].title).toContain('GitHub Actions 排队积压');
    expect(rows()[0].body).toContain('tool/ci_queue.mjs 的 actions-backlog');
    actions({ endedMs: T0 + 2 * HOUR });
    health({ scope: 'dev', atMs: T0 + 2 * HOUR });
    await go(T0 + 2 * HOUR);
    expect(rows().map((r) => r.status)).toEqual(['closed']);
  });

  it('还没好的一小时更新一次', () => {
    const sent = { [`push-stuck|cloud|${T0}`]: { last: T0, ended: false } };
    const list = (over) => unsent({ episodes: [episode(over)] }, sent).length;
    expect(list({ lastMs: T0 + 59 * MIN })).toBe(0);
    expect(list({ lastMs: T0 + HOUR })).toBe(1);
    expect(list({ endedMs: T0 + MIN })).toBe(1);
  });

  it('状态目录与调度器的一致', () => {
    expect(stateDirOf({ HOME: '/h' }, 'linux')).toBe('/h/.cache/fushi-heavy/sched');
    expect(stateDirOf({ FUSHI_HEAVY_DIR: '/x' }, 'win32')).toBe('\\x\\sched');
  });
});

it('会话直连数据库：问的是配置里那个库，拒绝时不带出凭据', async () => {
  const asked = [];
  const api = (ok) => throughApi({ CLOUDFLARE_ACCOUNT_ID: 'acc', CLOUDFLARE_API_TOKEN: 'secret-token' }, async (url, init) => {
    asked.push([url, JSON.parse(init.body)]);
    return { ok, status: ok ? 200 : 403, json: async () => ({ success: ok, result: [{ results: [{ n: 1 }] }] }) };
  });
  expect(await api(true).read('SELECT 1')).toEqual([{ n: 1 }]);
  expect(asked[0][0]).toMatch(/\/accounts\/acc\/d1\/database\/[0-9a-f-]{36}\/query$/);
  expect(asked[0][1]).toEqual({ sql: 'SELECT 1' });
  await expect(api(false).write('x')).rejects.toThrow(/^D1 接口拒绝（403）$/);
});
