// 拍板台列表的增量缓存（src/decisions.js listDecisions / deltaDecisions）：任何写入之后，增量结果必须与全量
// loadDecisions 逐行相同；快照被逐出 / 全量过期时退回全量。写入一律走真实写路径（*Plan、SET_VERDICT、留言、附件、分享）。
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { makeEnv } from './harness.js';
import { HttpError } from '../src/util.js';
import {
  ADD_NOTE_SQL, DECISION_LIMITS, INSERT_DECISION_SQL, LIST_DECISIONS_SQL, SET_FILES_SQL, SET_VERDICT_SQL,
  blockDecisionPlan, closeDecisionPlan, decisionReader, insertDecisionArgs, listDecisions, loadDecisions, normalizeDecision,
  revokeDecisionFileShare, runDecisionPlan, shareDecisionFile, unblockDecisionPlan,
} from '../src/decisions.js';

const T0 = Date.UTC(2026, 11, 1);
/** 列表读取时刻固定：快照链不会因 LIST_FULL_REFRESH_MS 过期，测的就是纯增量。 */
const READ_AT = T0;
const DEVS = ['devacct00000001', 'devacct00000002'];

/** 可复现的伪随机（mulberry32）。 @param {number} seed @returns {() => number} */
function rng(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

let store;
let had;
let prev;
beforeEach(() => {
  store = new Map();
  had = Object.prototype.hasOwnProperty.call(globalThis, 'caches');
  prev = globalThis.caches;
  globalThis.caches = {
    default: {
      match: async (k) => (store.has(k) ? new Response(store.get(k)) : undefined),
      put: async (k, res) => { store.set(k, await res.text()); },
    },
  };
});
afterEach(() => {
  if (had) globalThis.caches = prev;
  else delete globalThis.caches;
});

/**
 * 带 SQL 记录的环境：开发者账户、几条反馈原文、count 条旧事项（窗口接近 listMax，新事项会把旧的挤出去）。
 * @param {number} count
 * @returns {{env: object, sqls: string[]}}
 */
function setup(count) {
  const env = makeEnv();
  const raw = env.DB.raw;
  for (const [i, id] of DEVS.entries()) {
    raw.prepare(`INSERT INTO accounts (id, email_hash, nickname, discriminator, role, created_at) VALUES (?, ?, ?, ?, 'dev', 0)`)
      .run(id, `h${i}`, `开发者${i}`, i + 1);
  }
  raw.exec('BEGIN');
  for (let i = 0; i < count; i++) {
    const d = normalizeDecision({ id: `old${i}`, kind: i % 5 === 0 ? 'feedback' : 'pr', title: `旧事项 ${i}`, ask: '要不要' });
    raw.prepare(INSERT_DECISION_SQL).run(...insertDecisionArgs(d, T0 - (count - i) * 1000));
    if (i % 5 === 0) {
      raw.prepare(`INSERT INTO feedback (id, ticket_hash, category, title, body, created_at, updated_at) VALUES (?, 'x', 'bug', ?, '原文', 0, 0)`)
        .run(`old${i}`, `反馈 ${i}`);
    }
    if (i % 3 === 0) raw.prepare(ADD_NOTE_SQL).run(`old${i}`, i % 2 ? 'claude' : 'dev', DEVS[i % 2], `留言 ${i}`, T0 - (count - i) * 1000 + 1);
  }
  raw.exec('COMMIT');
  const sqls = [];
  const prepare = env.DB.prepare;
  env.DB.prepare = (sql) => {
    sqls.push(sql);
    return prepare(sql);
  };
  return { env, sqls };
}

/** @param {object} env @returns {string[]} */
function allIds(env) {
  return env.DB.raw.prepare('SELECT id FROM decisions ORDER BY rowid').all().map((r) => r.id);
}

/**
 * 一次随机写入（真实写路径）。业务上不允许的（409 等）直接跳过。
 * @param {object} env
 * @param {() => number} r
 * @param {{t: number, seq: number}} clock
 * @returns {Promise<boolean>} 这次的 now 是否没超过时钟（同一毫秒或晚提交：单靠它签名可能不变）
 */
async function randomWrite(env, r, clock) {
  // 时钟：大多前进，有时同一毫秒、有时比已提交的最大 updated_at 早一点（交错提交 / 别的机器时钟，回看窗口内）。
  const step = r();
  if (step >= 0.25) clock.t += Math.floor(r() * 5000);
  const lag = step < 0.25;
  const now = step >= 0.15 && step < 0.25 ? clock.t - Math.floor(r() * 60_000) : clock.t;
  const ids = allIds(env);
  const recent = ids.slice(-40);
  const pick = (list) => list[Math.floor(r() * list.length)];
  const id = r() < 0.85 ? pick(recent) : pick(ids);
  const dev = { id: pick(DEVS) };
  const read = decisionReader(env);
  const op = Math.floor(r() * 11);
  try {
    switch (op) {
      case 0: {
        clock.seq += 1;
        // 新事项通常是现在；偶尔带一个较早的 created_at（CLI 迁移 / 时钟），可能落进窗口中段或窗口外。
        const at = r() < 0.8 ? now : now - Math.floor(r() * 2_000_000);
        const d = normalizeDecision({ id: `n${clock.seq}`, kind: r() < 0.3 ? 'feedback' : 'design', title: `新事项 ${clock.seq}`, ask: '问', source: r() < 0.3 ? pick(ids) : null });
        await env.DB.prepare(INSERT_DECISION_SQL).bind(...insertDecisionArgs(d, at)).run();
        break;
      }
      case 1: {
        const v = pick(['do', 'skip', 'explain', 'later', 'never', 'do']);
        await env.DB.prepare(SET_VERDICT_SQL).bind(id, v, null, dev.id, now, now).run();
        break;
      }
      case 2:
      case 3: {
        const at = r() < 0.9 ? now : now - Math.floor(r() * 100_000);
        await env.DB.prepare(ADD_NOTE_SQL).bind(id, r() < 0.5 ? 'claude' : 'dev', r() < 0.2 ? null : dev.id, `留言 @${now}`, at).run();
        break;
      }
      case 4: {
        const p = await blockDecisionPlan(read, id, { on: pick(recent) }, '等它', now, dev.id);
        await runDecisionPlan(env, p.plan);
        break;
      }
      case 5: {
        const p = await blockDecisionPlan(read, id, { ask: { title: `追问 ${now}` } }, '维护者怎么看', now, dev.id);
        await runDecisionPlan(env, p.plan);
        break;
      }
      case 6: {
        const p = await blockDecisionPlan(read, id, { external: '上游' }, '等上游', now, dev.id);
        await runDecisionPlan(env, p.plan);
        break;
      }
      case 7: {
        const p = await unblockDecisionPlan(read, id, '等到了', now, dev.id);
        await runDecisionPlan(env, p.plan);
        break;
      }
      case 8: {
        await runDecisionPlan(env, closeDecisionPlan(id, r() < 0.7 ? 'done' : 'dropped', '处理完了', now, dev.id));
        break;
      }
      case 9: {
        const files = [{ name: 'a.png', type: 'image/png', key: `decisions/${id}/a.png`, bytes: 1 },
          { name: 'b.md', type: 'text/markdown', key: `decisions/${id}/b.md`, bytes: 2 }];
        await env.DB.prepare(SET_FILES_SQL).bind(id, JSON.stringify(files.slice(0, 1 + Math.floor(r() * 2))), now).run();
        break;
      }
      default: {
        if (r() < 0.6) await shareDecisionFile(env, dev, id, 0, now);
        else await revokeDecisionFileShare(env, id, 0, now);
      }
    }
  } catch (e) {
    if (!(e instanceof HttpError)) throw e;
  }
  return lag;
}

/** 列表里每条都对得上全量（含留言、分享、派生列），且窗口就是 listMax。 */
async function expectSameAsFull(env) {
  const got = await listDecisions(env, null, READ_AT);
  const want = await loadDecisions(env);
  expect(got).toEqual(want);
  return got;
}

describe('拍板台列表增量缓存', () => {
  for (const seed of [1, 2, 3]) {
    it(`随机写入后每一步增量 == 全量（seed ${seed}）`, async () => {
      const { env, sqls } = setup(DECISION_LIMITS.listMax - 20);
      const r = rng(seed);
      const clock = { t: T0, seq: 0 };
      await expectSameAsFull(env);
      let fulls = 0;
      for (let i = 0; i < 160; i++) {
        const writes = 1 + Math.floor(r() * 3);
        let lagged = false;
        for (let k = 0; k < writes; k++) lagged = (await randomWrite(env, r, clock)) || lagged;
        // 同一毫秒 / 晚提交的写入 updated_at 不超过已有最大值，单靠它签名可能不变（签名本身的边界，改前改后一样）；
        // 线上同一批里总有别的写入换签名，这里补一条留言，测的是签名换了之后回看窗口能把它捞回来。
        if (lagged) await env.DB.prepare(ADD_NOTE_SQL).bind(allIds(env)[0], 'claude', null, '换签名', clock.t + 1).run();
        sqls.length = 0;
        const got = await listDecisions(env, null, READ_AT);
        if (sqls.includes(LIST_DECISIONS_SQL)) fulls += 1;
        expect(got).toEqual(await loadDecisions(env));
      }
      // 只有第一次是全量；之后全靠增量（新事项把窗口挤满并往外推）。
      expect(fulls).toBe(0);
      expect(env.DB.raw.prepare('SELECT COUNT(*) AS c FROM decisions').get().c).toBeGreaterThan(DECISION_LIMITS.listMax);
    });
  }

  it('签名不变不读事项；快照被逐出 / 全量过期退回全量，结果照样一致', async () => {
    const { env, sqls } = setup(30);
    const r = rng(9);
    const clock = { t: T0, seq: 0 };
    await expectSameAsFull(env);

    sqls.length = 0;
    await listDecisions(env, null, READ_AT);
    expect(sqls).toHaveLength(1); // 只取了签名

    for (let i = 0; i < 5; i++) await randomWrite(env, r, clock);
    sqls.length = 0;
    await expectSameAsFull(env);
    expect(sqls.filter((s) => s === LIST_DECISIONS_SQL)).toHaveLength(1); // 只有 loadDecisions 自己那次

    store.clear(); // colo 逐出
    for (let i = 0; i < 5; i++) await randomWrite(env, r, clock);
    sqls.length = 0;
    await expectSameAsFull(env);
    expect(sqls.filter((s) => s === LIST_DECISIONS_SQL)).toHaveLength(2); // 退回全量 + 对照

    // 快照链超过 30 分钟：哪怕签名没变也重新全量（兜住签名覆盖不到的外部变化，如反馈原文被改）。
    env.DB.raw.prepare("UPDATE feedback SET body = '原文改过' WHERE id = 'old0'").run();
    const stale = await listDecisions(env, null, READ_AT + 60_000);
    expect(stale.find((x) => x.id === 'old0').feedback_body).toBe('原文');
    const refreshed = await listDecisions(env, null, READ_AT + 31 * 60_000);
    expect(refreshed.find((x) => x.id === 'old0').feedback_body).toBe('原文改过');

    // 坏快照当没有。
    for (const k of store.keys()) store.set(k, '{broken');
    await randomWrite(env, r, clock);
    sqls.length = 0;
    await expectSameAsFull(env);
    expect(sqls.filter((s) => s === LIST_DECISIONS_SQL)).toHaveLength(2);
  });

  it('子事项结单释放父项、父项结单：两端的 blocking / blocked_title 在增量下都对', async () => {
    const { env } = setup(5);
    const read = decisionReader(env);
    const dev = { id: DEVS[0] };
    for (const id of ['old1', 'old2', 'old3']) await env.DB.prepare(SET_VERDICT_SQL).bind(id, 'do', null, dev.id, T0, T0).run();
    await expectSameAsFull(env);
    await runDecisionPlan(env, (await blockDecisionPlan(read, 'old1', { on: 'old2' }, '等', T0 + 1, dev.id)).plan);
    await runDecisionPlan(env, (await blockDecisionPlan(read, 'old3', { on: 'old2' }, '也等', T0 + 2, dev.id)).plan);
    let rows = await expectSameAsFull(env);
    expect(JSON.parse(rows.find((x) => x.id === 'old2').blocking).map((e) => e.id).sort()).toEqual(['old1', 'old3']);
    expect(rows.find((x) => x.id === 'old1').blocked_title).toBe('旧事项 2');
    await runDecisionPlan(env, closeDecisionPlan('old3', 'done', '不做了', T0 + 3, dev.id));
    rows = await expectSameAsFull(env);
    expect(JSON.parse(rows.find((x) => x.id === 'old2').blocking).map((e) => e.id)).toEqual(['old1']);
    await runDecisionPlan(env, closeDecisionPlan('old2', 'done', '好了', T0 + 4, dev.id));
    rows = await expectSameAsFull(env);
    expect(rows.find((x) => x.id === 'old1').blocked_on).toBeNull();
    expect(JSON.parse(rows.find((x) => x.id === 'old2').blocking)).toEqual([]);
  });

  it('写入没 touch 另一端（手工 SQL）时，按变了的行补读受影响的 blocking / blocked_title', async () => {
    const { env, sqls } = setup(5);
    const raw = env.DB.raw;
    // 写入时刻彼此隔 10 分钟（超过回看窗口），每次增量只重读真正变了的行。
    raw.prepare("UPDATE decisions SET updated_at = ?1 WHERE id = 'old4'").run(T0 + 600_000);
    await expectSameAsFull(env);
    // old1 改成等 old2，但不 touch old2：old2 的 blocking 只能靠 staleDependents 补读。
    raw.prepare(`UPDATE decisions SET blocked_on = 'old2', blocked_at = ?1, updated_at = ?1 WHERE id = 'old1'`).run(T0 + 2 * 600_000);
    sqls.length = 0;
    let rows = await expectSameAsFull(env);
    expect(JSON.parse(rows.find((x) => x.id === 'old2').blocking).map((e) => e.id)).toEqual(['old1']);
    expect(sqls.some((q) => q.includes('json_each(?1)') && q.includes('blocked_title'))).toBe(true);
    // old2 改标题（只 touch 自己）：等它的 old1 的 blocked_title 跟着变。
    raw.prepare(`UPDATE decisions SET title = '改过的标题', updated_at = ?1 WHERE id = 'old2'`).run(T0 + 3 * 600_000);
    rows = await expectSameAsFull(env);
    expect(rows.find((x) => x.id === 'old1').blocked_title).toBe('改过的标题');
    // old1 改成等 old3，不 touch 两端：旧的 old2 少一个、新的 old3 多一个。
    raw.prepare(`UPDATE decisions SET blocked_on = 'old3', updated_at = ?1 WHERE id = 'old1'`).run(T0 + 4 * 600_000);
    rows = await expectSameAsFull(env);
    expect(JSON.parse(rows.find((x) => x.id === 'old2').blocking)).toEqual([]);
    expect(JSON.parse(rows.find((x) => x.id === 'old3').blocking).map((e) => e.id)).toEqual(['old1']);
    // 先给还不存在的 id 留言（留言表无外键，wrangler CLI 能这么写），再建这条：新事项带上它的旧留言。
    raw.prepare(ADD_NOTE_SQL).run('later1', 'claude', null, '先留的言', T0 + 5 * 600_000);
    await expectSameAsFull(env);
    raw.prepare(INSERT_DECISION_SQL).run(...insertDecisionArgs(normalizeDecision({ id: 'later1', title: '后建', ask: '问' }), T0 + 6 * 600_000));
    rows = await expectSameAsFull(env);
    expect(rows.find((x) => x.id === 'later1').notes.map((n) => n.body)).toEqual(['先留的言']);
  });
});
