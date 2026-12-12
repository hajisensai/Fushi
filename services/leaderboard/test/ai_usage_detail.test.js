// AI 用量明细（迁移 0030；src/ai_usage_detail.js、/dev/usage、tool/agent_usage_detail.mjs）。
import { describe, expect, it } from 'vitest';
import { mkdtempSync, mkdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { call, makeEnv, registerUser } from './harness.js';
import { hex, sha256 } from '../src/util.js';
import {
  buildUsageView, coldExtra, fmtMoney, fmtTokens, normalizeDetail, parseUsageQuery, rowCost,
} from '../src/ai_usage_detail.js';
import {
  COLD_THRESHOLD, aggregateDetail, buildPriceIndex, maskProject, modelCandidates, projectName, resolvePrices,
} from '../../../tool/agent_usage_detail.mjs';

const NOW = Date.UTC(2026, 11, 1, 12);
const DAY = 86400 * 1000;
const TOKEN = 'usage-token-0123456789abcdef';
const auth = { Authorization: `Bearer ${TOKEN}` };
const basic = { Authorization: `Basic ${btoa('admin:pw')}` };

const row = (over = {}) => ({
  harness: 'claude', model: 'claude-opus-5-5', project: 'fushi', kind: 'main',
  requests: 10, input: 1000, output: 2000, cacheRead: 900_000, cacheWrite: 97_000, cacheWrite1h: 7000,
  coldN: 2, coldIdle: 40_000, coldCompact: 20_000, coldModel: 0, coldOther: 0, ...over,
});
const session = (over = {}) => ({
  sid: 'abcdef012345', harness: 'claude', project: 'fushi', model: 'claude-opus-5-5',
  requests: 10, mainN: 8, mainCtx: 1_600_000, input: 1000, output: 2000, cacheRead: 900_000, cacheWrite: 97_000,
  cacheWrite1h: 7000, coldN: 2, coldTokens: 60_000, coldCause: 'idle', ...over,
});
const PRICE = { model: 'claude-opus-5-5', in: 5, out: 25, cw: 6.25, cr: 0.5 };
// 单天的简写：over 里的 day / rows / sessions 进 days[0]，其余（source / prices / days）在外层。
const body = ({ day = '2026-12-01', rows = [row()], sessions = [session()], ...over } = {}) => (
  { source: 'pc', days: [{ day, rows, sessions }], prices: [PRICE], ...over });
const post = (env, b, headers = auth) => call(env, 'POST', '/v1/ci/usage/detail', { body: b, headers, now: NOW });

async function devCookie(env) {
  const dev = await registerUser(env, 'dev', { now: NOW });
  expect((await call(env, 'POST', `/admin/api/accounts/${dev.id}/role`, { headers: basic, body: { role: 'dev' }, now: NOW })).status).toBe(200);
  const token = 'utok'.padEnd(43, 'x');
  env.DB.raw.prepare('INSERT INTO dev_sessions (token_hash, account_id, expires_at) VALUES (?, ?, ?)')
    .run(hex(await sha256(new TextEncoder().encode(token))), dev.id, NOW + DAY);
  return `fushi_dev=${token}`;
}

describe('明细上传', () => {
  it('没配 token 404；token 不对 401', async () => {
    expect((await post(makeEnv(), body())).status).toBe(404);
    const env = makeEnv({ USAGE_UPLOAD_TOKEN: TOKEN });
    expect((await post(env, body(), { Authorization: 'Bearer nope' })).status).toBe(401);
  });

  it('整天覆盖：重传不累加，少掉的行被删；别的机器 / 别的天不动', async () => {
    const env = makeEnv({ USAGE_UPLOAD_TOKEN: TOKEN });
    expect((await post(env, body({ rows: [row(), row({ project: 'other' })] }))).data).toEqual({ days: 1, accepted: 2, sessions: 1, prices: 1 });
    await post(env, body({ source: 'laptop' }));
    await post(env, body({ day: '2026-11-30' }));
    await post(env, body({ rows: [row({ requests: 99 })], sessions: [] }));
    const rows = env.DB.raw.prepare('SELECT day, source, project, requests FROM ai_usage_detail ORDER BY day, source, project').all();
    expect(rows.map((r) => `${r.day} ${r.source} ${r.project} ${r.requests}`)).toEqual([
      '2026-11-30 pc fushi 10', '2026-12-01 laptop fushi 10', '2026-12-01 pc fushi 99',
    ]);
    expect(env.DB.raw.prepare('SELECT COUNT(*) AS n FROM ai_usage_sessions').get().n).toBe(2);
    const p = env.DB.raw.prepare('SELECT * FROM ai_usage_prices').all();
    expect(p).toHaveLength(1);
    expect(p[0]).toMatchObject({ model: 'claude-opus-5-5', p_in: 5, p_out: 25, p_cw: 6.25, p_cr: 0.5 });
    // 数字列存成整数，不是 JSON 抽出来的文本。
    expect(env.DB.raw.prepare("SELECT typeof(requests) AS t, typeof(cold_idle) AS c FROM ai_usage_detail LIMIT 1").get()).toEqual({ t: 'integer', c: 'integer' });
  });

  it('拒绝坏数据', () => {
    const bad = (b) => expect(() => normalizeDetail(b, NOW)).toThrow();
    bad(null);
    bad(body({ source: 'A B' }));
    bad(body({ day: '2026-02-31' }));
    bad(body({ day: '2030-01-01' }));
    bad(body({ rows: [row({ harness: 'x' })] }));
    bad(body({ rows: [row({ kind: 'both' })] }));
    bad(body({ rows: [row({ project: 'a\nb' })] }));
    bad(body({ rows: [row({ output: 1.5 })] }));
    bad(body({ rows: [row({ cacheWrite1h: 1e9 })] }));
    bad(body({ rows: [row(), row()] }));
    bad(body({ sessions: [session({ sid: '../x' })] }));
    bad(body({ sessions: [session({ coldCause: 'start' })] }));
    bad(body({ prices: [{ ...PRICE, in: -1 }] }));
    bad(body({ days: [] }));
    bad({ source: 'pc', days: [{ day: '2026-12-01', rows: [] }, { day: '2026-12-01', rows: [] }] });
    expect(normalizeDetail(body({ rows: [], sessions: [], prices: [] }), NOW).days[0].rows).toEqual([]);
  });

  it('一次请求带多天：只覆盖带上来的那几天，语句数与天数无关', async () => {
    const env = makeEnv({ USAGE_UPLOAD_TOKEN: TOKEN });
    await post(env, body({ day: '2026-11-01' }));
    const days = [];
    for (let i = 0; i < 60; i += 1) {
      const day = new Date(NOW - i * DAY).toISOString().slice(0, 10);
      days.push({ day, rows: [row({ requests: i + 1 })], sessions: i % 2 ? [session()] : [] });
    }
    let batches = 0;
    let stmts = 0;
    const real = env.DB.batch.bind(env.DB);
    env.DB.batch = (list) => {
      // 只数明细上传自己的那一批（测试装置在写请求后还会刷一遍榜单快照）。
      if (list.some((x) => x.sql.includes("ai_usage_"))) {
        batches += 1;
        stmts += list.length;
      }
      return real(list);
    };
    expect((await post(env, { source: 'pc', days, prices: [PRICE] })).data).toEqual({ days: 60, accepted: 60, sessions: 30, prices: 1 });
    expect([batches, stmts]).toEqual([1, 5]);
    const got = env.DB.raw.prepare('SELECT day, requests FROM ai_usage_detail ORDER BY day DESC').all();
    expect(got).toHaveLength(60);
    expect(got[0]).toEqual({ day: '2026-12-01', requests: 1 });
    // 11-01 在这 60 天里：被新值覆盖而不是多出一行。
    expect(got.find((r) => r.day === '2026-11-01').requests).toBe(31);
    expect(env.DB.raw.prepare('SELECT COUNT(*) AS n FROM ai_usage_sessions').get().n).toBe(30);
  });
});

describe('折算', () => {
  const p = { p_in: 5, p_out: 25, p_cw: 6.25, p_cr: 0.5 };
  it('费用：1 小时档缓存写按 2 倍输入价', () => {
    const r = { input: 1e6, output: 1e6, cache_write: 2e6, cache_write_1h: 1e6, cache_read: 1e6 };
    expect(rowCost(r, p)).toBeCloseTo(5 + 25 + 6.25 + 10 + 0.5, 6);
    expect(rowCost(r, undefined)).toBeNull();
  });
  it('冷启动多花 = 重算 token ×（写缓存价 − 读缓存价）', () => {
    expect(coldExtra(1e6, p)).toBeCloseTo(5.75, 6);
    expect(coldExtra(1e6, { ...p, p_cr: 9 })).toBe(0);
    expect(coldExtra(1e6, undefined)).toBeNull();
  });
  it('数字格式', () => {
    expect([fmtTokens(0), fmtTokens(999), fmtTokens(1500), fmtTokens(8_460_000), fmtTokens(181_100_000), fmtTokens(8_780_000_000)])
      .toEqual(['0', '999', '2k', '8.46M', '181.1M', '8.78B']);
    expect([fmtMoney(0.004), fmtMoney(40.21), fmtMoney(2589.4)]).toEqual(['<$0.01', '$40.21', '$2,589']);
  });
});

describe('查询范围（UTC 日）', () => {
  const q = (s) => parseUsageQuery(new URLSearchParams(s), NOW);
  it('预设与自定义', () => {
    expect(q('')).toMatchObject({ r: '7d', from: '2026-11-25', to: '2026-12-01' });
    expect(q('r=today')).toMatchObject({ from: '2026-12-01', to: '2026-12-01' });
    expect(q('r=30d')).toMatchObject({ from: '2026-11-02' });
    expect(q('r=month')).toMatchObject({ from: '2026-12-01' });
    expect(q('from=2026-11-10&to=2026-11-12')).toMatchObject({ r: 'custom', from: '2026-11-10', to: '2026-11-12' });
    // 表单带着和预设一样的日期：仍是预设。
    expect(q('r=30d&from=2026-11-02&to=2026-12-01')).toMatchObject({ r: '30d' });
    // 反了 / 太长 / 乱填：退回默认。
    expect(q('from=2026-11-12&to=2026-11-10')).toMatchObject({ r: '7d' });
    expect(q('from=2025-01-01&to=2026-11-10')).toMatchObject({ r: '7d' });
    expect(q('r=nope&metric=x&dim=y')).toMatchObject({ r: '7d', metric: 'cost', dim: 'source' });
  });
});

describe('/dev/usage', () => {
  it('没登录跳登录页；空库不报错', async () => {
    const env = makeEnv({ USAGE_UPLOAD_TOKEN: TOKEN });
    expect((await call(env, 'GET', '/dev/usage', { now: NOW })).status).toBe(303);
    const page = await call(env, 'GET', '/dev/usage', { headers: { Cookie: await devCookie(env) }, now: NOW });
    expect(page.status).toBe(200);
    expect(page.data).toContain('还没有上传数据');
  });

  it('汇总、筛选、归因与浪费速览', async () => {
    const env = makeEnv({ USAGE_UPLOAD_TOKEN: TOKEN });
    const Cookie = await devCookie(env);
    await post(env, body({
      rows: [row(), row({ kind: 'sub', requests: 5, input: 0, output: 1000, cacheRead: 0, cacheWrite: 0, cacheWrite1h: 0, coldN: 0, coldIdle: 0, coldCompact: 0 }),
        row({ model: 'mystery-1', project: '<b>x', requests: 1, coldN: 0, coldIdle: 0, coldCompact: 0 })],
    }));
    await post(env, body({ source: 'laptop', day: '2026-11-30', rows: [row({ harness: 'codex', model: 'gpt-x', project: '' })], sessions: [], prices: [] }));
    const get = (qs = '') => call(env, 'GET', `/dev/usage${qs}`, { headers: { Cookie }, now: NOW });

    const page = (await get()).data;
    expect(page).not.toMatch(/<script/i);
    expect(page).toContain('&#60;b&#62;x');
    expect(page).not.toContain('<b>x');
    expect(page).toContain('总请求 26 次');
    expect(page).toContain('未定价');
    expect(page).toContain('空闲过期');
    expect(page).toContain('href="/dev/usage?src=laptop"');

    // 只看 pc 的 opus：10 + 5 次请求；新计算 = 1000 + 97000 + 2000 + 1000。
    const one = (await get('?src=pc&m=claude-opus-5-5&dim=project')).data;
    expect(one).toContain('总请求 15 次');
    expect(one).toContain('<td class="num">101k');
    expect(one).toContain('清除筛选');
    // 表单的「全部项目」哨兵值不当成项目名。
    expect((await get('?p=*')).data).toContain('总请求 26 次');
    expect((await get('?p=')).data).toContain('总请求 10 次');
    expect((await get('?waste=fat')).data).toContain('建议拆新会话');
    expect(page).toContain('会话费用');
    expect(page).toContain('1 个会话');
  });

  it('会话费用：跨天跨模型合并、逐模型计价、按费用排序；「全部」从最早一天起', async () => {
    const env = makeEnv({ USAGE_UPLOAD_TOKEN: TOKEN });
    const Cookie = await devCookie(env);
    const zero = { cacheRead: 0, cacheWrite: 0, cacheWrite1h: 0, coldN: 0, coldTokens: 0, coldCause: '', mainN: 1, mainCtx: 0, requests: 1 };
    const prices = [PRICE, { model: 'cheap-1', in: 1, out: 2, cw: 1, cr: 1 }];
    // 会话 A：两天、两个模型。opus 每天 1M 输入各 $5，cheap 1M 输出 $2：近 7 天 $7，全部 $12。
    await post(env, body({ day: '2026-09-15', prices, sessions: [session({ sid: 'sessA', ...zero, input: 1e6, output: 0 })] }));
    await post(env, body({
      prices,
      sessions: [
        session({ sid: 'sessA', ...zero, input: 1e6, output: 0 }),
        session({ sid: 'sessA', model: 'cheap-1', ...zero, input: 0, output: 1e6 }),
        session({ sid: 'sessB', ...zero, input: 2e5, output: 0 }),
        session({ sid: 'sessC', model: 'mystery-1', ...zero, input: 5, output: 5 }),
      ],
    }));
    const get = (qs = '') => call(env, 'GET', `/dev/usage${qs}`, { headers: { Cookie }, now: NOW });
    // 同一个 (会话, 模型) 重复才算重复；同会话不同模型收得下。
    expect(() => normalizeDetail(body({ sessions: [session(), session()] }), NOW)).toThrow();

    const week = (await get()).data;
    expect(week).toContain('3 个会话');
    expect(week).toContain('约 $7.00');
    expect(week).not.toContain('约 $12.00');

    const all = (await get('?r=all')).data;
    expect(all).toContain('2026-09-15 — 2026-12-01');
    expect(all).toContain('约 $12.00');
    expect(all).toContain('09-15 — 12-01');
    expect(all).toContain('claude-opus-5-5<br>cheap-1');
    // 费用高的在前；未定价的排最后。
    expect(all.indexOf('<code>sessA</code>')).toBeLessThan(all.indexOf('<code>sessB</code>'));
    expect(all.indexOf('<code>sessB</code>')).toBeLessThan(all.indexOf('<code>sessC</code>'));
    // 「全部」之外的范围链接不带日期；筛选表单提交回来仍是「全部」。
    expect(all).toContain('href="/dev/usage?r=all&#38;dim=project"');
    expect(parseUsageQuery(new URLSearchParams('r=all'), NOW, '2026-09-15')).toMatchObject({ r: 'all', from: '2026-09-15', to: '2026-12-01' });
    expect(parseUsageQuery(new URLSearchParams('r=all'), NOW, null)).toMatchObject({ r: 'all', from: '2026-12-01' });
  });

  it('身份：子代理按类型上传、筛选、归因；会话里列出子代理；旧会话行标「旧数据」', async () => {
    const env = makeEnv({ USAGE_UPLOAD_TOKEN: TOKEN });
    const Cookie = await devCookie(env);
    const sub = { kind: 'sub', requests: 4, input: 0, output: 4000, cacheRead: 0, cacheWrite: 0, cacheWrite1h: 0, coldN: 0, coldIdle: 0, coldCompact: 0 };
    const ssub = { requests: 4, mainN: 0, mainCtx: 0, input: 0, output: 4000, cacheRead: 0, cacheWrite: 0, cacheWrite1h: 0, coldN: 0, coldTokens: 0, coldCause: '' };
    expect((await post(env, body({
      rows: [row({ agent: 'main' }), row({ ...sub, agent: 'reviewer' }), row({ ...sub, agent: 'wf:general', requests: 2 })],
      sessions: [session({ agent: 'main' }), session({ ...ssub, agent: 'reviewer' }), session({ ...ssub, agent: 'wf:general', requests: 2 })],
    }))).status).toBe(200);
    // 老上传端不带 agent：明细按 kind 补，会话行记成 *。
    await post(env, body({ day: '2026-11-30', rows: [row({ kind: 'sub' })], sessions: [session({ sid: 'oldsess' })] }));
    const stored = env.DB.raw.prepare('SELECT day, agent, kind FROM ai_usage_detail ORDER BY day, agent').all();
    expect(stored.map((r) => `${r.day} ${r.agent} ${r.kind}`)).toEqual([
      '2026-11-30 unknown sub', '2026-12-01 main main', '2026-12-01 reviewer sub', '2026-12-01 wf:general sub',
    ]);
    expect(env.DB.raw.prepare("SELECT agent FROM ai_usage_sessions WHERE sid = 'oldsess'").get().agent).toBe('*');
    // 身份和 kind 对不上、字符不对：拒。
    expect(() => normalizeDetail(body({ rows: [row({ agent: 'reviewer' })] }), NOW)).toThrow();
    expect(() => normalizeDetail(body({ rows: [row({ kind: 'sub', agent: 'main' })] }), NOW)).toThrow();
    expect(() => normalizeDetail(body({ rows: [row({ kind: 'sub', agent: 'a b' })] }), NOW)).toThrow();
    // 同一 (会话, 模型) 不同身份收得下。
    expect(() => normalizeDetail(body({ sessions: [session({ agent: 'main' }), session({ agent: 'scout' })] }), NOW)).not.toThrow();

    const get = async (qs = '') => (await call(env, 'GET', `/dev/usage${qs}`, { headers: { Cookie }, now: NOW })).data;
    const page = await get();
    expect(page).toContain('总请求 26 次');
    expect(page).toContain('仅子任务');
    expect(page).toContain('<option value="wf:general">general（workflow）</option>');
    expect(page).toContain('旧数据');
    expect(page).toContain('身份功能上线前上传的会话');
    // 会话行里列出子代理，链接到身份筛选。
    expect(page).toContain('href="/dev/usage?a=reviewer"');
    expect(await get('?k=sub')).toContain('总请求 16 次');
    expect(await get('?k=main')).toContain('总请求 10 次');
    expect(await get('?a=reviewer')).toContain('总请求 4 次');
    const byAgent = await get('?dim=agent');
    expect(byAgent).toContain('>主会话</a>');
    expect(byAgent).toContain('>子任务（类型未知）</a>');
    expect(byAgent).toContain('href="/dev/usage?dim=agent&#38;a=wf%3Ageneral"');
    // Token 构成、近 90 天、排序链接。
    const comp = await get('?group=tokens&metric=total&r=90d');
    expect(comp).toContain('class="on" href="/dev/usage?r=90d&#38;metric=total&#38;group=tokens"');
    expect(comp).toContain('读缓存');
    expect(page).toContain('href="/dev/usage?sort=req"');
    expect(await get('?sort=req')).toContain('href="/dev/usage?sort=req&#38;dir=asc"');
  });

  it('buildUsageView：归因排序、设备 × Harness、Token 构成趋势', () => {
    const db = (o) => ({
      day: '2026-12-01', source: 'pc', harness: 'claude', model: 'm0', project: 'a', kind: 'main', agent: 'main', requests: 1,
      input: 100, output: 100, cache_read: 800, cache_write: 100, cache_write_1h: 0,
      cold_n: 0, cold_idle: 0, cold_compact: 0, cold_model: 0, cold_other: 0, updated_at: NOW, ...o,
    });
    const rows = [db({}), db({ harness: 'codex', requests: 5 }), db({ source: 'mac', input: 5000 })];
    const v = (qs) => buildUsageView(rows, [], new Map(), parseUsageQuery(new URLSearchParams(qs), NOW));
    expect(v('dim=sh&sort=req').table.map((a) => a.key)).toEqual(['pc|codex', 'mac|claude', 'pc|claude']);
    expect(v('dim=sh&sort=req&dir=asc').table[0].key).not.toBe('pc|codex');
    expect(v('dim=source&sort=input').table[0]).toMatchObject({ key: 'mac', input: 5000, total: 6000 });
    const t = v('group=tokens&metric=fresh');
    expect(t.series.map((s) => s.key)).toEqual(['input', 'output', 'cw']);
    expect(t.series[0].total).toBe(5200);
    expect(v('group=tokens&metric=total').series.at(-1)).toMatchObject({ key: 'cr', total: 2400 });
  });

  it('buildUsageView：命中率、主 / 子比例、趋势补零与「其它」', () => {
    const db = (o) => ({
      day: '2026-12-01', source: 'pc', harness: 'claude', model: 'm0', project: 'a', kind: 'main', requests: 1,
      input: 100, output: 100, cache_read: 800, cache_write: 100, cache_write_1h: 0,
      cold_n: 0, cold_idle: 0, cold_compact: 0, cold_model: 0, cold_other: 0, updated_at: NOW, ...o,
    });
    const rows = [db({}), db({ kind: 'sub', day: '2026-11-29' }), ...[1, 2, 3, 4, 5, 6].map((i) => db({ model: `m${i}`, requests: 10 - i }))];
    const q = parseUsageQuery(new URLSearchParams('metric=req&group=model'), NOW);
    const v = buildUsageView(rows, [], new Map(), q);
    expect(v.total.hitRate).toBeCloseTo(0.8, 6);
    expect(v.days).toHaveLength(7);
    expect(v.series).toHaveLength(6);
    expect(v.series.at(-1)).toMatchObject({ key: null, total: 6 });
    expect(v.series.reduce((s, x) => s + x.total, 0)).toBe(v.total.requests);
    expect(v.table[0]).toMatchObject({ key: 'pc', mainFresh: 2100, subFresh: 300 });
    expect(v.unpriced).toHaveLength(7);
  });
});

describe('上传端汇总（tool/agent_usage_detail.mjs）', () => {
  const line = (id, ts, u, extra = {}) => JSON.stringify({
    type: 'assistant', timestamp: ts, requestId: `req_${id}`, sessionId: 'sess-0001-aaaa-bbbb', cwd: 'D:\\APP\\demo',
    message: { id, model: 'claude-opus-5-5', usage: { input_tokens: 10, output_tokens: 100, cache_read_input_tokens: 0, cache_creation_input_tokens: 0, ...u } },
    ...extra,
  });

  it('冷启动原因、流式重复行、子任务、fork 重复', () => {
    const root = mkdtempSync(join(tmpdir(), 'fushi-usage-'));
    const proj = join(root, 'claude', 'D--APP-demo');
    mkdirSync(join(proj, 'sess-0001', 'subagents'), { recursive: true });
    const big = COLD_THRESHOLD + 5000;
    const h1 = { cache_creation: { ephemeral_1h_input_tokens: big, ephemeral_5m_input_tokens: 0 } };
    writeFileSync(join(proj, 'sess-0001.jsonl'), [
      line('m1', '2026-12-01T01:00:00Z', { cache_creation_input_tokens: big, ...h1 }),                 // 会话第一条：start，不算
      line('m2', '2026-12-01T01:01:00Z', { cache_read_input_tokens: big, output_tokens: 5 }),
      line('m2', '2026-12-01T01:01:00Z', { cache_read_input_tokens: big, output_tokens: 50 }),         // 同一响应的流式重复行
      line('m3', '2026-12-01T01:30:00Z', { cache_read_input_tokens: big }),                            // 1h 档内，命中
      line('m4', '2026-12-01T03:00:00Z', { cache_creation_input_tokens: big, ...h1 }),                 // 隔了 90 分钟：idle
      JSON.stringify({ type: 'system', subtype: 'compact_boundary', timestamp: '2026-12-01T03:01:00Z' }),
      line('m5', '2026-12-01T03:02:00Z', { cache_creation_input_tokens: big, ...h1 }),                 // 压缩后：compact
      line('m6', '2026-12-01T03:03:00Z', { cache_creation_input_tokens: 100, cache_read_input_tokens: big }),
    ].join('\n'));
    writeFileSync(join(proj, 'sess-0001', 'subagents', 'agent-a1.jsonl'),
      line('s1', '2026-12-01T03:04:00Z', { cache_creation_input_tokens: big }, { isSidechain: true }));
    writeFileSync(join(proj, 'sess-0001', 'subagents', 'agent-a1.meta.json'), JSON.stringify({ agentType: 'reviewer' }));
    // workflow 里的代理：带 wf: 前缀；没有 meta 文件的类型未知。
    mkdirSync(join(proj, 'sess-0001', 'subagents', 'workflows', 'wf_1'), { recursive: true });
    writeFileSync(join(proj, 'sess-0001', 'subagents', 'workflows', 'wf_1', 'agent-w1.jsonl'),
      line('w1', '2026-12-01T03:05:00Z', {}, { isSidechain: true }));
    writeFileSync(join(proj, 'sess-0001', 'subagents', 'workflows', 'wf_1', 'agent-w1.meta.json'), JSON.stringify({ agentType: 'general', inWorkflowRun: true }));
    writeFileSync(join(proj, 'sess-0001', 'subagents', 'agent-a2.jsonl'),
      line('s2', '2026-12-01T03:06:00Z', {}, { isSidechain: true }));
    // fork：把 m1 抄进新文件再接着聊。抄来的行不重复计数。
    writeFileSync(join(proj, 'sess-0002.jsonl'), [
      line('m1', '2026-12-01T01:00:00Z', { cache_creation_input_tokens: big, ...h1 }, { sessionId: 'sess-0002-cccc' }),
      line('f1', '2026-12-01T01:00:30Z', { cache_read_input_tokens: big }, { sessionId: 'sess-0002-cccc' }),
    ].join('\n'));

    const out = aggregateDetail({ claude: join(root, 'claude'), codex: join(root, 'nope') }, 3, NOW, { showProjects: ['demo'] });
    expect(out).toHaveLength(1);
    const [d] = out;
    const main = d.rows.find((r) => r.kind === 'main');
    const sub = d.rows.find((r) => r.agent === 'reviewer');
    expect(d.rows.filter((r) => r.kind === 'sub').map((r) => r.agent).sort()).toEqual(['reviewer', 'unknown', 'wf:general']);
    expect(main.agent).toBe('main');
    expect(d.sessions.filter((x) => x.sid === 'sess-0001-aa').map((x) => x.agent).sort()).toEqual(['main', 'reviewer', 'unknown', 'wf:general']);
    expect(main).toMatchObject({ harness: 'claude', project: 'demo', requests: 7, coldN: 2, coldIdle: big, coldCompact: big, coldModel: 0, coldOther: 0 });
    expect(main.output).toBe(100 * 6 + 50);
    expect(main.cacheWrite1h).toBe(big * 3);
    expect(sub).toMatchObject({ requests: 1, coldN: 0 });
    const s = d.sessions.find((x) => x.coldN > 0);
    expect(s).toMatchObject({ sid: 'sess-0001-aa', mainN: 6, coldN: 2, coldTokens: big * 2, model: 'claude-opus-5-5' });
    // 汇总出来的东西服务端收得下。
    expect(() => normalizeDetail({ source: 'pc', days: [d], prices: [] }, NOW)).not.toThrow();
  });

  it('Codex：token_usage_record 按 response_id 去重，input 扣掉缓存部分', () => {
    const root = mkdtempSync(join(tmpdir(), 'fushi-usage-'));
    const dir = join(root, 'codex', '2026', '12', '01');
    mkdirSync(dir, { recursive: true });
    const rec = (rid, ts, usage) => JSON.stringify({ timestamp: ts, type: 'token_usage_record', payload: { response_id: rid, usage } });
    writeFileSync(join(dir, 'rollout-x.jsonl'), [
      JSON.stringify({ timestamp: '2026-12-01T02:00:00Z', type: 'session_meta', payload: { id: 'codex-sess-0001', cwd: 'D:\\APP\\fushi-wt\\some-branch' } }),
      JSON.stringify({ timestamp: '2026-12-01T02:00:01Z', type: 'turn_context', payload: { model: 'gpt-6.2-sol' } }),
      rec('r1', '2026-12-01T02:00:02Z', { input_tokens: 30000, cached_input_tokens: 0, cache_write_input_tokens: 0, output_tokens: 50 }),
      JSON.stringify({ timestamp: '2026-12-01T02:00:02Z', type: 'event_msg', payload: { type: 'token_count', info: { total_token_usage: { total_tokens: 1 }, last_token_usage: { input_tokens: 30000, output_tokens: 50 } } } }),
      rec('r1', '2026-12-01T02:00:03Z', { input_tokens: 30000, cached_input_tokens: 0, cache_write_input_tokens: 0, output_tokens: 50 }),
      rec('r2', '2026-12-01T02:00:10Z', { input_tokens: 31000, cached_input_tokens: 30000, cache_write_input_tokens: 0, output_tokens: 70 }),
    ].join('\n'));
    const [d] = aggregateDetail({ claude: join(root, 'nope'), codex: join(root, 'codex') }, 3, NOW);
    expect(d.rows).toHaveLength(1);
    expect(d.rows[0]).toMatchObject({ harness: 'codex', model: 'gpt-6.2-sol', project: 'fushi', kind: 'main', requests: 2, input: 31000, cacheRead: 30000, output: 120, coldN: 0 });
    // 子代理：算进父会话，身份取 agent_role（没有就是 subagent）。
    writeFileSync(join(dir, 'rollout-sub.jsonl'), [
      JSON.stringify({ timestamp: '2026-12-01T03:00:00Z', type: 'session_meta', payload: { id: 'child-thread-9', session_id: 'codex-sess-0001', thread_source: 'subagent', cwd: 'D:/APP/fushi', source: { subagent: { thread_spawn: { agent_role: 'explorer', agent_path: '/root/x' } } } } }),
      JSON.stringify({ timestamp: '2026-12-01T03:00:01Z', type: 'turn_context', payload: { model: 'gpt-6.2-sol' } }),
      rec('c1', '2026-12-01T03:00:02Z', { input_tokens: 100, cached_input_tokens: 0, cache_write_input_tokens: 0, output_tokens: 5 }),
    ].join('\n'));
    const [d2] = aggregateDetail({ claude: join(root, 'nope'), codex: join(root, 'codex') }, 3, NOW);
    expect(d2.rows.find((r) => r.kind === 'sub')).toMatchObject({ agent: 'explorer', requests: 1 });
    expect(d2.sessions.find((x) => x.agent === 'explorer').sid).toBe('codex-sess-0001'.slice(0, 12));
  });

  it('白名单之外的项目名在本机换成代号', () => {
    expect(maskProject('fushi')).toBe('fushi');
    expect(maskProject('Fushi.moe')).toBe('Fushi.moe');
    expect(maskProject('fushi-subtitles')).toBe('fushi-subtitles');
    expect(maskProject('edf6-all-forces/main')).toMatch(/^项目 #[0-9a-f]{4}$/);
    expect(maskProject('edf6-all-forces/main')).toBe(maskProject('EDF6-all-forces/main'));
    expect(maskProject('botxiaoxiao')).not.toBe(maskProject('edf6-all-forces/main'));
    expect(maskProject('')).toBe('');
    expect(maskProject('(scratch)')).toBe('(scratch)');
    expect(maskProject('fushi', [])).toMatch(/^项目 #/);
    expect(maskProject('secret', ['sec'])).toBe('secret');
  });

  it('项目名与模型价目匹配', () => {
    expect(projectName('D:\\APP\\vs_claude_code\\fushi.moe')).toBe('fushi.moe');
    expect(projectName('/home/u/myrepo/.worktrees/feat-x')).toBe('myrepo');
    expect(projectName('/home/u/myrepo/.claude/worktrees/feat-x')).toBe('myrepo');
    expect(projectName('D:\\APP\\fushi-wt\\dev-usage')).toBe('fushi');
    expect(projectName('D:/APP/edf6-all-forces/main')).toBe('edf6-all-forces/main');
    expect(projectName('D:/APP/edf6-all-forces/main/.claude/worktrees/x-1')).toBe('edf6-all-forces/main');
    expect(projectName('D:/main')).toBe('main');
    expect(projectName('C:/Users/u/AppData/Roaming/Claude/scratch-workspaces/a/b/scratch-1')).toBe('(scratch)');
    expect(projectName('C:/Users/u/.claude/projects/x/memory')).toBe('(.claude)');
    expect(projectName('C:/Users/u/AppData/Local/Temp/wf_1')).toBe('(临时目录)');
    expect(projectName('')).toBe('');
    expect(modelCandidates('us.anthropic.claude-opus-4-5-20251101-v1:0')).toContain('claude-opus-4-5');
    expect(modelCandidates('claude-opus-4-5[1m]')).toContain('claude-opus-4.5');
    const index = buildPriceIndex({
      reseller: { models: { 'claude-opus-4-5': { cost: { input: 99, output: 99 } } } },
      anthropic: { models: { 'claude-opus-4-5': { cost: { input: 5, output: 25, cache_read: 0.5, cache_write: 6.25 } }, free: { cost: {} } } },
      openrouter: { models: { 'openai/gpt-x': { cost: { input: 1, output: 2 } } } },
    });
    expect(resolvePrices(index, ['claude-opus-4-5@20251101', 'gpt-x', 'nothing'])).toEqual([
      { model: 'claude-opus-4-5@20251101', in: 5, out: 25, cw: 6.25, cr: 0.5 },
      { model: 'gpt-x', in: 1, out: 2, cw: 1, cr: 1 },
    ]);
  });
});
