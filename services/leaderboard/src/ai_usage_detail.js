// AI 用量明细与处理台「用量」页（GET /dev/usage，devconsole.js 挂路由）。表结构见 migrations/0030_ai_usage_detail.sql。
//
//   POST /v1/ci/usage/detail  [Bearer USAGE_UPLOAD_TOKEN]
//     {source, days: [{day, rows: [...], sessions: [...]}], prices: [...]}   一台机器若干天的完整明细，每天整天覆盖。
//     一次请求不管带多少天都只跑固定几条语句（json_each 展开）：Workers Free 每次调用最多 50 条 D1 查询。
//
// 页面口径参照 NekroAI/kitestring 的用量页（照口径重写）：
//   新计算 = input + 缓存写 + output；缓存命中率 = 缓存读 / (input + 缓存写 + 缓存读)；
//   折算费用 = (input × 输入价 + output × 输出价 + 5 分钟档缓存写 × 写缓存价 + 1 小时档缓存写 × 2 × 输入价 + 缓存读 × 读缓存价) / 1e6；
//   冷启动多花 = 重算 token × (写缓存价 − 读缓存价) / 1e6。没有单价的模型不计入费用，页面标「未定价」。
// 与它的差别：数据是上传端按 UTC 日汇总的（不是按分钟），所以日期一律按 UTC、趋势最细到天；没有「需求」维度；
// 会话明细按「天 × 会话 × 模型 × 身份」存，费用逐行按该模型的单价算。
// 身份（agent，迁移 0031）：main 主会话；子代理是它的类型（scout / worker / reviewer …），workflow 里的带 wf: 前缀；
//   unknown 子任务但不知道类型；* 是 0031 之前上传的会话行（主 / 子混在一行，重传后消失）。

import { HttpError, timingSafeEqual, utcDateKey } from './util.js';
import { spend } from './budget.js';
import { MODEL_RE } from './ai_usage.js';
import { esc } from './pages.js';

const DAY_MS = 86400 * 1000;

export const DETAIL_LIMITS = {
  /** 请求体上限；也保证单个 json_each 参数远低于 D1 的 2 MB 单值上限。 */
  maxBodyBytes: 1536 * 1024,
  /** 一次请求最多带几天。 */
  maxDays: 400,
  maxRows: 600,
  maxSessions: 400,
  maxPrices: 200,
  maxAgeDays: 400,
  maxCount: 1e13,
  /** 自定义范围最长天数。 */
  maxRangeDays: 400,
  /** 会话费用榜默认 / 展开后列几条。 */
  sessionTop: 30,
  sessionAll: 5000,
  /** 浪费速览每栏列几条。 */
  wasteTop: 5,
  /** 趋势图最多几个分组，其余并成「其它」。 */
  trendSeries: 5,
};

const SOURCE_RE = /^[a-z0-9_-]{1,32}$/;
const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;
const SID_RE = /^[A-Za-z0-9_-]{1,16}$/;
const AGENT_RE = /^[A-Za-z0-9._:-]{1,64}$/;
const HARNESSES = ['claude', 'codex', 'agy', 'other'];
const KINDS = ['main', 'sub'];
const CAUSES = ['idle', 'compact', 'model', 'other'];
const HARNESS_LABEL = { claude: 'Claude Code', codex: 'Codex', agy: 'Antigravity', other: '其它' };
const CAUSE_LABEL = { idle: '空闲过期', compact: '压缩重建', model: '切换模型', other: '其他原因' };

function requireUploadToken(request, env) {
  const token = typeof env.USAGE_UPLOAD_TOKEN === 'string' ? env.USAGE_UPLOAD_TOKEN : '';
  if (!token) throw new HttpError(404, 'not_found');
  const auth = request.headers.get('Authorization') || '';
  const given = auth.startsWith('Bearer ') ? auth.slice(7).trim() : '';
  if (!given || !timingSafeEqual(given, token)) throw new HttpError(401, 'unauthorized');
}

function count(v, what) {
  if (!Number.isInteger(v) || v < 0 || v > DETAIL_LIMITS.maxCount) throw new HttpError(400, 'bad_usage', what);
  return v;
}

function project(v) {
  // eslint-disable-next-line no-control-regex
  if (typeof v !== 'string' || v.length > 64 || /[\u0000-\u001f\u007f]/.test(v)) throw new HttpError(400, 'bad_usage', 'project');
  return v;
}

function oneOf(v, list, what) {
  if (!list.includes(v)) throw new HttpError(400, 'bad_usage', what);
  return v;
}

/**
 * 身份：老上传端不带 agent 时按 kind 补（main / unknown）；带了就要和 kind 对得上。
 * @param {unknown} v
 * @param {string} kind
 * @returns {string}
 */
function agent(v, kind) {
  if (v === undefined) return kind === 'main' ? 'main' : 'unknown';
  if (typeof v !== 'string' || !AGENT_RE.test(v) || (v === 'main') !== (kind === 'main')) throw new HttpError(400, 'bad_usage', 'agent');
  return v;
}

function model(v) {
  if (typeof v !== 'string' || !MODEL_RE.test(v)) throw new HttpError(400, 'bad_usage', 'model');
  return v;
}

/**
 * 校验并规整上传体。
 * @param {unknown} body
 * @param {number} now
 * @returns {{source: string, days: {day: string, rows: object[], sessions: object[]}[], prices: object[]}}
 */
export function normalizeDetail(body, now) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw new HttpError(400, 'bad_usage');
  const { source, days, prices = [] } = /** @type {any} */ (body);
  if (typeof source !== 'string' || !SOURCE_RE.test(source)) throw new HttpError(400, 'bad_usage', 'source');
  if (!Array.isArray(days) || days.length === 0 || days.length > DETAIL_LIMITS.maxDays) throw new HttpError(400, 'bad_usage', 'days');
  if (!Array.isArray(prices) || prices.length > DETAIL_LIMITS.maxPrices) throw new HttpError(400, 'bad_usage', 'prices');
  const oldest = utcDateKey(now - DETAIL_LIMITS.maxAgeDays * DAY_MS);
  const newest = utcDateKey(now + DAY_MS);
  const obj = (r, what) => {
    if (!r || typeof r !== 'object' || Array.isArray(r)) throw new HttpError(400, 'bad_usage', what);
    return r;
  };
  const uniq = (seen, key) => {
    if (seen.has(key)) throw new HttpError(400, 'bad_usage', 'duplicate');
    seen.add(key);
  };
  const tokens = (r) => {
    const t = {
      requests: count(r.requests, 'requests'),
      input: count(r.input, 'input'),
      output: count(r.output, 'output'),
      cacheRead: count(r.cacheRead, 'cacheRead'),
      cacheWrite: count(r.cacheWrite, 'cacheWrite'),
      cacheWrite1h: count(r.cacheWrite1h, 'cacheWrite1h'),
    };
    if (t.cacheWrite1h > t.cacheWrite) throw new HttpError(400, 'bad_usage', 'cacheWrite1h');
    return t;
  };
  const seenDays = new Set();
  const outDays = days.map((rawDay) => {
    const { day, rows, sessions = [] } = obj(rawDay, 'day');
    if (typeof day !== 'string' || !DAY_RE.test(day) || utcDateKey(Date.parse(`${day}T00:00:00Z`)) !== day
      || day < oldest || day > newest) {
      throw new HttpError(400, 'bad_usage', 'day');
    }
    uniq(seenDays, day);
    if (!Array.isArray(rows) || rows.length > DETAIL_LIMITS.maxRows) throw new HttpError(400, 'bad_usage', 'rows');
    if (!Array.isArray(sessions) || sessions.length > DETAIL_LIMITS.maxSessions) throw new HttpError(400, 'bad_usage', 'sessions');
    const seenRows = new Set();
    const outRows = rows.map((raw) => {
      const r = obj(raw, 'row');
      const kind = oneOf(r.kind, KINDS, 'kind');
      const out = {
        harness: oneOf(r.harness, HARNESSES, 'harness'),
        model: model(r.model),
        project: project(r.project),
        kind,
        agent: agent(r.agent, kind),
        ...tokens(r),
        coldN: count(r.coldN, 'coldN'),
        coldIdle: count(r.coldIdle, 'coldIdle'),
        coldCompact: count(r.coldCompact, 'coldCompact'),
        coldModel: count(r.coldModel, 'coldModel'),
        coldOther: count(r.coldOther, 'coldOther'),
      };
      uniq(seenRows, `${out.harness}|${out.model}|${out.project}|${out.agent}`);
      return out;
    });
    const seenSess = new Set();
    const outSess = sessions.map((raw) => {
      const x = obj(raw, 'session');
      if (typeof x.sid !== 'string' || !SID_RE.test(x.sid)) throw new HttpError(400, 'bad_usage', 'sid');
      const out = {
        sid: x.sid,
        harness: oneOf(x.harness, HARNESSES, 'harness'),
        project: project(x.project),
        model: model(x.model),
        // 老上传端的会话行主 / 子混在一起：记成 *。
        agent: x.agent === undefined ? '*' : agent(x.agent, x.agent === 'main' ? 'main' : 'sub'),
        ...tokens(x),
        mainN: count(x.mainN, 'mainN'),
        mainCtx: count(x.mainCtx, 'mainCtx'),
        coldN: count(x.coldN, 'coldN'),
        coldTokens: count(x.coldTokens, 'coldTokens'),
        coldCause: oneOf(x.coldCause, ['', ...CAUSES], 'coldCause'),
      };
      uniq(seenSess, `${out.harness}|${out.sid}|${out.model}|${out.agent}`);
      return out;
    });
    return { day, rows: outRows, sessions: outSess };
  });
  const seenPrice = new Set();
  const outPrices = prices.map((raw) => {
    const p = obj(raw, 'price');
    const num = (v) => {
      if (typeof v !== 'number' || !Number.isFinite(v) || v < 0 || v > 1e5) throw new HttpError(400, 'bad_usage', 'price');
      return v;
    };
    const out = { model: model(p.model), in: num(p.in), out: num(p.out), cw: num(p.cw), cr: num(p.cr) };
    uniq(seenPrice, out.model);
    return out;
  });
  return { source, days: outDays, prices: outPrices };
}

/**
 * 接收一台机器若干天的明细：每天先删该（day, source）再整批写入（重传幂等）；单价按模型覆盖。
 * 语句数固定（最多 5 条），与天数无关。
 * @param {any} env
 * @param {Request} request
 * @param {unknown} body
 * @param {number} now
 * @returns {Promise<{days: number, accepted: number, sessions: number, prices: number}>}
 */
export async function recordUsageDetail(env, request, body, now) {
  requireUploadToken(request, env);
  const d = normalizeDetail(body, now);
  const rows = d.days.flatMap((x) => x.rows.map((r) => ({ day: x.day, ...r })));
  const sessions = d.days.flatMap((x) => x.sessions.map((r) => ({ day: x.day, ...r })));
  // 删旧行也算写入：按「新行 × 2」保守扣预算。
  await spend(env, 'write_rows', (rows.length + sessions.length) * 2 + d.prices.length, now);
  const dayList = JSON.stringify(d.days.map((x) => x.day));
  const stmts = [
    env.DB.prepare('DELETE FROM ai_usage_detail WHERE source = ?1 AND day IN (SELECT value FROM json_each(?2))').bind(d.source, dayList),
    env.DB.prepare('DELETE FROM ai_usage_sessions WHERE source = ?1 AND day IN (SELECT value FROM json_each(?2))').bind(d.source, dayList),
  ];
  if (rows.length) {
    stmts.push(env.DB.prepare(
      `INSERT INTO ai_usage_detail (day, source, harness, model, project, kind, agent, requests, input, output, cache_read,
         cache_write, cache_write_1h, cold_n, cold_idle, cold_compact, cold_model, cold_other, updated_at)
       SELECT j.value ->> 'day', ?1, j.value ->> 'harness', j.value ->> 'model', j.value ->> 'project', j.value ->> 'kind',
         j.value ->> 'agent', j.value ->> 'requests', j.value ->> 'input', j.value ->> 'output', j.value ->> 'cacheRead',
         j.value ->> 'cacheWrite', j.value ->> 'cacheWrite1h', j.value ->> 'coldN', j.value ->> 'coldIdle',
         j.value ->> 'coldCompact', j.value ->> 'coldModel', j.value ->> 'coldOther', ?2
       FROM json_each(?3) AS j`,
    ).bind(d.source, now, JSON.stringify(rows)));
  }
  if (sessions.length) {
    stmts.push(env.DB.prepare(
      `INSERT INTO ai_usage_sessions (day, source, sid, harness, project, model, agent, requests, main_n, main_ctx, input, output,
         cache_read, cache_write, cache_write_1h, cold_n, cold_tokens, cold_cause)
       SELECT j.value ->> 'day', ?1, j.value ->> 'sid', j.value ->> 'harness', j.value ->> 'project', j.value ->> 'model',
         j.value ->> 'agent', j.value ->> 'requests', j.value ->> 'mainN', j.value ->> 'mainCtx', j.value ->> 'input', j.value ->> 'output',
         j.value ->> 'cacheRead', j.value ->> 'cacheWrite', j.value ->> 'cacheWrite1h', j.value ->> 'coldN',
         j.value ->> 'coldTokens', j.value ->> 'coldCause'
       FROM json_each(?2) AS j`,
    ).bind(d.source, JSON.stringify(sessions)));
  }
  if (d.prices.length) {
    stmts.push(env.DB.prepare(
      `INSERT INTO ai_usage_prices (model, p_in, p_out, p_cw, p_cr, updated_at)
       SELECT j.value ->> 'model', j.value ->> 'in', j.value ->> 'out', j.value ->> 'cw', j.value ->> 'cr', ?1
       FROM json_each(?2) AS j WHERE true
       ON CONFLICT (model) DO UPDATE SET p_in = excluded.p_in, p_out = excluded.p_out, p_cw = excluded.p_cw,
         p_cr = excluded.p_cr, updated_at = excluded.updated_at`,
    ).bind(now, JSON.stringify(d.prices)));
  }
  await env.DB.batch(stmts);
  return { days: d.days.length, accepted: rows.length, sessions: sessions.length, prices: d.prices.length };
}

// ---- 查询参数 ----

const RANGES = ['today', '7d', '30d', '90d', 'month', 'all', 'custom'];
const RANGE_LABEL = { today: '今日', '7d': '近 7 天', '30d': '近 30 天', '90d': '近 90 天', month: '本月', all: '全部', custom: '自定义' };
const METRICS = ['cost', 'total', 'fresh', 'req'];
const METRIC_LABEL = { cost: '费用', total: '总 Token', fresh: '新计算', req: '请求' };
const GROUPS = ['source', 'harness', 'model', 'project', 'agent', 'tokens'];
const GROUP_LABEL = { source: '设备', harness: 'Harness', model: '模型', project: '项目', agent: '身份', tokens: 'Token 构成' };
const DIMS = ['source', 'harness', 'sh', 'model', 'project', 'agent'];
const DIM_LABEL = { source: '设备', harness: 'Harness', sh: '设备 × Harness', model: '模型', project: '项目', agent: '身份' };
const KIND_FILTER = ['', 'main', 'sub'];
const KIND_LABEL = { '': '全部', main: '仅主会话', sub: '仅子任务' };
const SORTS = ['total', 'fresh', 'input', 'output', 'cache', 'hit', 'cost', 'req', 'cold'];
const WASTES = ['cold', 'fat'];
const SESS = ['top', 'all'];
const DEFAULTS = { r: '7d', metric: 'cost', group: 'harness', dim: 'source', waste: 'cold', sess: 'top', k: '', sort: 'cost', dir: 'desc' };
/** 写进链接的视图状态（等于默认值的省掉），顺序就是 URL 里的顺序。 */
const STATE_KEYS = ['r', 'metric', 'group', 'dim', 'waste', 'sess', 'k', 'sort', 'dir'];
/** 筛选条件（空串表示不筛）；项目 p 另算，因为空串本身是「未归属项目」。 */
const FILTER_KEYS = ['src', 'h', 'm', 'a'];
const TOKEN_PARTS = ['input', 'output', 'cw', 'cr'];
const TOKEN_LABEL = { input: '输入', output: '输出', cw: '写缓存', cr: '读缓存' };

/**
 * 解析 /dev/usage 的查询串。范围按 UTC 日：today = 今天；7d / 30d / 90d = 含今天往前；month = 本月 1 日起；
 * all = 从库里最早的一天（minDay，没有数据时就是今天）起；custom = from..to（含两端）。
 * @param {URLSearchParams} sp
 * @param {number} now
 * @param {string | null} [minDay]
 */
export function parseUsageQuery(sp, now, minDay = null) {
  const pick = (name, list) => (list.includes(sp.get(name)) ? sp.get(name) : DEFAULTS[name]);
  const today = utcDateKey(now);
  let r = pick('r', RANGES);
  const back = { '7d': 6, '30d': 29, '90d': 89 };
  const preset = (name) => (back[name] ? utcDateKey(now - back[name] * DAY_MS)
    : name === 'month' ? `${today.slice(0, 8)}01` : name === 'all' && minDay && minDay < today ? minDay : today);
  if (r === 'custom') r = DEFAULTS.r;
  let from = preset(r);
  let to = today;
  // 筛选表单总会带上日期框里的 from / to：和当前预设范围一样就还是预设，改过才算自定义。
  const f = sp.get('from') || '';
  const t = sp.get('to') || '';
  const ok = DAY_RE.test(f) && DAY_RE.test(t) && f <= t && Number.isFinite(Date.parse(`${f}T00:00:00Z`))
    && Number.isFinite(Date.parse(`${t}T00:00:00Z`))
    && (Date.parse(`${t}T00:00:00Z`) - Date.parse(`${f}T00:00:00Z`)) / DAY_MS < DETAIL_LIMITS.maxRangeDays;
  if (ok && (f !== from || t !== to)) {
    r = 'custom';
    from = f;
    to = t;
  }
  const text = (name, max) => (sp.get(name) || '').slice(0, max);
  return {
    r, from, to, today,
    metric: pick('metric', METRICS), group: pick('group', GROUPS), dim: pick('dim', DIMS), waste: pick('waste', WASTES),
    sess: pick('sess', SESS), k: pick('k', KIND_FILTER), sort: pick('sort', SORTS), dir: pick('dir', ['desc', 'asc']),
    src: text('src', 32), h: text('h', 16), p: sp.has('p') ? text('p', 64) : null, m: text('m', 128), a: text('a', 64),
  };
}

/** 保留当前参数、改掉 over 里的几项后的链接（等于默认值的不写进 URL）。 */
function link(q, over = {}) {
  const v = { ...q, ...over };
  const sp = new URLSearchParams();
  for (const k of STATE_KEYS) if (v[k] !== DEFAULTS[k]) sp.set(k, v[k]);
  if (v.r === 'custom') {
    sp.set('from', q.from);
    sp.set('to', q.to);
  }
  for (const k of FILTER_KEYS) if (v[k]) sp.set(k, v[k]);
  if (v.p !== null && v.p !== undefined) sp.set('p', v.p);
  const s = sp.toString();
  return `/dev/usage${s ? `?${s}` : ''}`;
}

// ---- 计算 ----

const fresh = (r) => r.input + r.cache_write + r.output;
const allTokens = (r) => fresh(r) + r.cache_read;
const coldTokens = (r) => r.cold_idle + r.cold_compact + r.cold_model + r.cold_other;

/** 身份 → 主会话 / 子任务；* 是 0031 之前的会话行，分不出来。 */
export function agentKind(a) {
  return a === 'main' ? 'main' : a === '*' ? '' : 'sub';
}

/** 身份的显示名。 */
export function agentLabel(a) {
  if (a === 'main') return '主会话';
  if (a === 'unknown') return '子任务（类型未知）';
  if (a === '*') return '旧数据（主 / 子未分）';
  if (a.startsWith('wf:')) return a === 'wf:unknown' ? 'workflow 代理（类型未知）' : `${a.slice(3)}（workflow）`;
  return a;
}

/** 一行的折算费用；没有单价返回 null。 */
export function rowCost(r, p) {
  if (!p) return null;
  const cw1h = Math.min(Math.max(r.cache_write_1h, 0), r.cache_write);
  return (r.input * p.p_in + r.output * p.p_out + (r.cache_write - cw1h) * p.p_cw + cw1h * 2 * p.p_in + r.cache_read * p.p_cr) / 1e6;
}

/** 一行费用按 token 种类拆开（Token 构成趋势用）；没有单价返回 null。 */
function partCost(r, p) {
  if (!p) return null;
  const cw1h = Math.min(Math.max(r.cache_write_1h, 0), r.cache_write);
  return {
    input: (r.input * p.p_in) / 1e6,
    output: (r.output * p.p_out) / 1e6,
    cw: ((r.cache_write - cw1h) * p.p_cw + cw1h * 2 * p.p_in) / 1e6,
    cr: (r.cache_read * p.p_cr) / 1e6,
  };
}

/** 冷启动多花的钱：重算的 token 本来可以按读缓存价付。 */
export function coldExtra(tokens, p) {
  if (!p) return null;
  const diff = p.p_cw - p.p_cr;
  return diff > 0 && tokens > 0 ? (tokens * diff) / 1e6 : 0;
}

const emptyAgg = () => ({
  requests: 0, total: 0, fresh: 0, input: 0, output: 0, cacheWrite: 0, cacheWrite1h: 0, cacheRead: 0, inputSide: 0,
  cost: 0, unpricedFresh: 0, mainFresh: 0, subFresh: 0, coldN: 0, coldTokens: 0, coldCost: 0,
});

function addRow(a, r, p) {
  const f = fresh(r);
  a.requests += r.requests;
  a.total += allTokens(r);
  a.fresh += f;
  a.input += r.input;
  a.output += r.output;
  a.cacheWrite += r.cache_write;
  a.cacheWrite1h += r.cache_write_1h;
  a.cacheRead += r.cache_read;
  a.inputSide += r.input + r.cache_write + r.cache_read;
  const c = rowCost(r, p);
  if (c === null) a.unpricedFresh += f;
  else a.cost += c;
  if (r.kind === 'sub') a.subFresh += f;
  else a.mainFresh += f;
  a.coldN += r.cold_n;
  a.coldTokens += coldTokens(r);
  a.coldCost += coldExtra(coldTokens(r), p) || 0;
}

const hitRate = (a) => (a.inputSide > 0 ? a.cacheRead / a.inputSide : null);

/** 归因表按哪一列排。 */
const SORT_VALUE = {
  total: (a) => a.total, fresh: (a) => a.fresh, input: (a) => a.input, output: (a) => a.output,
  cache: (a) => a.cacheWrite + a.cacheRead, hit: (a) => (a.hitRate === null ? -1 : a.hitRate), cost: (a) => a.cost,
  req: (a) => a.requests, cold: (a) => a.coldN,
};

/** 身份排序：主会话在前，其余按显示名（同类型的普通版和 workflow 版挨着）。 */
const agentOrder = (a, b) => {
  if (a === 'main' || b === 'main') return a === b ? 0 : a === 'main' ? -1 : 1;
  const x = agentLabel(a);
  const y = agentLabel(b);
  return x < y ? -1 : x > y ? 1 : 0;
};

/**
 * 把库里的行算成页面要的数。纯函数，方便测。
 * @param {object[]} allRows  范围内全部明细行（未按筛选条件过滤）
 * @param {object[]} allSessions
 * @param {Map<string, object>} prices
 * @param {ReturnType<typeof parseUsageQuery>} q
 */
export function buildUsageView(allRows, allSessions, prices, q) {
  const options = {
    src: [...new Set(allRows.map((r) => r.source))].sort(),
    h: [...new Set(allRows.map((r) => r.harness))].sort(),
    p: [...new Set(allRows.map((r) => r.project))].sort(),
    m: [...new Set(allRows.map((r) => r.model))].sort(),
    a: [...new Set(allRows.map((r) => r.agent))].sort(agentOrder),
  };
  const match = (r, kind) => (!q.src || r.source === q.src) && (!q.h || r.harness === q.h)
    && (q.p === null || r.project === q.p) && (!q.m || r.model === q.m) && (!q.a || r.agent === q.a) && (!q.k || kind === q.k);
  const rows = allRows.filter((r) => match(r, r.kind));
  const sessions = allSessions.filter((s) => match(s, agentKind(s.agent)));

  const total = emptyAgg();
  const causes = { idle: 0, compact: 0, model: 0, other: 0 };
  const dims = new Map();
  const trend = new Map();
  const lastUpload = new Map();
  const metricValue = (r, p) => (q.metric === 'cost' ? (rowCost(r, p) || 0) : q.metric === 'total' ? allTokens(r)
    : q.metric === 'fresh' ? fresh(r) : r.requests);
  // Token 构成：每种 token 一组。费用按各自单价拆；新计算不含缓存读；「请求」拆不开，按 token 数画。
  const partValues = (r, p) => {
    if (q.metric === 'cost') return partCost(r, p) || { input: 0, output: 0, cw: 0, cr: 0 };
    return { input: r.input, output: r.output, cw: r.cache_write, cr: q.metric === 'fresh' ? 0 : r.cache_read };
  };
  const addTrend = (key, day, v) => {
    if (!trend.has(key)) trend.set(key, { total: 0, days: new Map() });
    const t = trend.get(key);
    t.total += v;
    t.days.set(day, (t.days.get(day) || 0) + v);
  };
  for (const r of rows) {
    const p = prices.get(r.model);
    addRow(total, r, p);
    for (const c of CAUSES) causes[c] += r[`cold_${c}`];
    const dk = q.dim === 'sh' ? `${r.source}|${r.harness}` : r[q.dim];
    if (!dims.has(dk)) dims.set(dk, emptyAgg());
    addRow(dims.get(dk), r, p);
    if (q.group === 'tokens') {
      const parts = partValues(r, p);
      for (const k of TOKEN_PARTS) addTrend(k, r.day, parts[k]);
    } else addTrend(r[q.group], r.day, metricValue(r, p));
    if ((lastUpload.get(r.source) || 0) < r.updated_at) lastUpload.set(r.source, r.updated_at);
  }

  const days = [];
  for (let t = Date.parse(`${q.from}T00:00:00Z`); t <= Date.parse(`${q.to}T00:00:00Z`); t += DAY_MS) days.push(utcDateKey(t));
  let series;
  if (q.group === 'tokens') {
    // 构成的四组顺序固定、不并「其它」；全是 0 的那组（比如新计算下的缓存读）不画。
    series = TOKEN_PARTS.filter((k) => (trend.get(k)?.total || 0) > 0)
      .map((key) => ({ key, color: TOKEN_PARTS.indexOf(key), total: trend.get(key).total, values: days.map((d) => trend.get(key).days.get(d) || 0) }));
  } else {
    const ranked = [...trend.entries()].sort((a, b) => b[1].total - a[1].total || (a[0] < b[0] ? -1 : 1));
    const head = ranked.slice(0, DETAIL_LIMITS.trendSeries);
    const tail = ranked.slice(DETAIL_LIMITS.trendSeries);
    series = head.map(([key, t], i) => ({ key, color: i, total: t.total, values: days.map((d) => t.days.get(d) || 0) }));
    if (tail.length) {
      series.push({
        key: null,
        color: null,
        total: tail.reduce((s, [, t]) => s + t.total, 0),
        values: days.map((d) => tail.reduce((s, [, t]) => s + (t.days.get(d) || 0), 0)),
      });
    }
  }

  // 会话榜：同一会话跨天、跨模型、跨身份合并（库里一行是「天 × 会话 × 模型 × 身份」，费用逐行按该模型的单价算）。
  const bySession = new Map();
  for (const s of sessions) {
    const k = `${s.source}|${s.harness}|${s.sid}`;
    let a = bySession.get(k);
    if (!a) {
      bySession.set(k, (a = {
        sid: s.sid, source: s.source, harness: s.harness, project: s.project, requests: 0, mainN: 0, mainCtx: 0,
        fresh: 0, cacheRead: 0, inputSide: 0, unpricedFresh: 0, models: {}, firstDay: s.day, lastDay: s.day,
        cost: 0, priced: false, coldN: 0, coldTokens: 0, coldCost: 0, causes: {},
        subFresh: 0, subCost: 0, subRequests: 0, agents: {}, legacy: false,
      }));
    }
    const p = prices.get(s.model);
    const f = fresh(s);
    const c = rowCost(s, p);
    a.requests += s.requests;
    a.mainN += s.main_n;
    a.mainCtx += s.main_ctx;
    a.coldN += s.cold_n;
    a.coldTokens += s.cold_tokens;
    a.fresh += f;
    a.cacheRead += s.cache_read;
    a.inputSide += s.input + s.cache_write + s.cache_read;
    a.models[s.model] = (a.models[s.model] || 0) + f;
    if (s.day < a.firstDay) a.firstDay = s.day;
    if (s.day > a.lastDay) a.lastDay = s.day;
    if (p) {
      a.priced = true;
      a.cost += c;
      a.coldCost += coldExtra(s.cold_tokens, p);
    } else a.unpricedFresh += f;
    if (s.cold_cause) a.causes[s.cold_cause] = (a.causes[s.cold_cause] || 0) + s.cold_tokens;
    const kind = agentKind(s.agent);
    if (kind === 'sub') {
      a.subFresh += f;
      a.subCost += c || 0;
      a.subRequests += s.requests;
      a.agents[s.agent] = (a.agents[s.agent] || 0) + (c ?? 0) + f * 1e-12;
    } else if (kind === '') a.legacy = true;
  }
  const sess = [...bySession.values()];
  const topCause = (c) => Object.entries(c).sort((a, b) => b[1] - a[1]).find(([, v]) => v > 0)?.[0] || '';
  const cold = sess.filter((s) => s.coldN > 0)
    .sort((a, b) => b.coldCost - a.coldCost || b.coldTokens - a.coldTokens)
    .slice(0, DETAIL_LIMITS.wasteTop)
    .map((s) => ({ ...s, cause: topCause(s.causes) }));
  const fat = sess.filter((s) => s.mainN > 0)
    .sort((a, b) => b.mainCtx - a.mainCtx)
    .slice(0, DETAIL_LIMITS.wasteTop)
    .map((s) => {
      const avg = s.mainCtx / s.mainN;
      return { ...s, avgContext: avg, advice: avg >= 145000 ? 'split' : (avg >= 80000 || s.mainN >= 40) ? 'compact' : '' };
    });

  const byCost = [...sess].sort((a, b) => b.cost - a.cost || b.fresh - a.fresh || (a.sid < b.sid ? -1 : 1));
  const sessionList = byCost.slice(0, q.sess === 'all' ? DETAIL_LIMITS.sessionAll : DETAIL_LIMITS.sessionTop).map((x) => ({
    ...x, hitRate: hitRate(x), models: Object.entries(x.models).sort((a, b) => b[1] - a[1]).map(([k]) => k),
    agents: Object.entries(x.agents).sort((a, b) => b[1] - a[1]).map(([k]) => k),
  }));
  const sortBy = SORT_VALUE[q.sort];
  const sign = q.dir === 'asc' ? -1 : 1;
  const table = [...dims.entries()].map(([key, a]) => ({ key, ...a, hitRate: hitRate(a) }))
    .sort((a, b) => sign * (sortBy(b) - sortBy(a)) || b.fresh - a.fresh || (a.key < b.key ? -1 : 1));
  const models = [...new Set(rows.map((r) => r.model))].sort();
  return {
    q, options, days, series, table, cold, fat, lastUpload,
    sessions: sessionList, sessionCount: sess.length, sessionCost: sess.reduce((t, x) => t + x.cost, 0),
    total: { ...total, hitRate: hitRate(total) },
    topCause: topCause(causes),
    models: models.map((m) => ({ model: m, price: prices.get(m) || null })),
    unpriced: models.filter((m) => !prices.has(m)),
    legacy: allSessions.some((s) => s.agent === '*'),
    empty: allRows.length === 0,
  };
}

/**
 * @param {any} env
 * @param {URLSearchParams} sp
 * @param {number} now
 */
export async function loadUsageView(env, sp, now) {
  const minDay = sp.get('r') === 'all' ? await env.DB.prepare('SELECT MIN(day) AS d FROM ai_usage_detail').first('d') : null;
  const q = parseUsageQuery(sp, now, minDay);
  const [rows, sessions, prices] = await Promise.all([
    env.DB.prepare('SELECT * FROM ai_usage_detail WHERE day >= ?1 AND day <= ?2').bind(q.from, q.to).all(),
    env.DB.prepare('SELECT * FROM ai_usage_sessions WHERE day >= ?1 AND day <= ?2').bind(q.from, q.to).all(),
    env.DB.prepare('SELECT * FROM ai_usage_prices').all(),
  ]);
  return buildUsageView(rows.results, sessions.results, new Map(prices.results.map((p) => [p.model, p])), q);
}

// ---- 渲染 ----

/** token 数：1.23B / 12.3M / 1.23M / 123k。 */
export function fmtTokens(n) {
  if (!Number.isFinite(n) || n <= 0) return '0';
  if (n >= 1e9) return `${Number((n / 1e9).toFixed(2))}B`;
  if (n >= 1e6) return `${Number((n / 1e6).toFixed(n >= 1e7 ? 1 : 2))}M`;
  if (n >= 1e3) return `${Math.round(n / 1e3)}k`;
  return String(Math.round(n));
}

export function fmtMoney(v) {
  if (v > 0 && v < 0.01) return '<$0.01';
  return v >= 1000 ? `$${Math.round(v).toLocaleString('en-US')}` : `$${v.toFixed(2)}`;
}

const fmtInt = (n) => Number(n).toLocaleString('en-US');

/** 占比：不到 1% 的写「<1%」。 */
function fmtPct(part, whole) {
  if (!(whole > 0) || !(part > 0)) return '0%';
  const pct = (part / whole) * 100;
  return pct < 1 ? '<1%' : `${Math.round(pct)}%`;
}

function fmtHit(rate) {
  if (rate === null) return '—';
  const pct = rate * 100;
  return `${pct >= 99 && pct < 100 ? pct.toFixed(1) : Math.round(pct)}%`;
}

function hitTone(rate) {
  if (rate === null) return ['', '暂无'];
  if (rate >= 0.9) return ['ok', '健康'];
  if (rate >= 0.6) return ['warn', '偏低'];
  return ['new', '偏差'];
}

function keyLabel(dim, key) {
  if (key === null) return '其它';
  if (dim === 'harness') return HARNESS_LABEL[key] || key;
  if (dim === 'project') return key || '未归属项目';
  if (dim === 'agent') return agentLabel(key);
  if (dim === 'tokens') return TOKEN_LABEL[key] || key;
  if (dim === 'sh') {
    const [src, h] = key.split('|');
    return `${src} · ${HARNESS_LABEL[h] || h}`;
  }
  return key;
}

function tabs(items, current, href) {
  return `<span class="seg">${items.map(([k, label]) => `<a${k === current ? ' class="on"' : ''} href="${esc(href(k))}">${esc(label)}</a>`).join('')}</span>`;
}

const colorClass = (s) => `u${s.color === null ? 'x' : s.color}`;

function stackedBars(view) {
  const { days, series, q } = view;
  const fmt = q.metric === 'cost' ? fmtMoney : q.metric === 'req' && q.group !== 'tokens' ? fmtInt : fmtTokens;
  const sums = days.map((_, i) => series.reduce((s, x) => s + x.values[i], 0));
  const max = Math.max(...sums, 0);
  if (!(max > 0)) return '<p class="muted">这个范围内没有数据。</p>';
  // 纵轴顶取 {1, 2, 2.5, 4, 5, 8} × 10ⁿ 里不小于最大值的最小值，分四格。
  const mag = 10 ** Math.floor(Math.log10(max));
  const top = [1, 2, 2.5, 4, 5, 8, 10].map((m) => m * mag).find((t) => t >= max);
  const step = 100 / days.length;
  const w = Math.min(step * 0.52, 9);
  let bars = '';
  days.forEach((d, i) => {
    let y = 100;
    const tip = `${d} · 合计 ${fmt(sums[i])}${series.filter((s) => s.values[i] > 0).map((s) => ` · ${keyLabel(q.group, s.key)} ${fmt(s.values[i])}`).join('')}`;
    series.forEach((s) => {
      const h = (s.values[i] / top) * 100;
      if (!(h > 0)) return;
      y -= h;
      bars += `<rect class="${colorClass(s)}" x="${(i * step + (step - w) / 2).toFixed(2)}" y="${y.toFixed(2)}" width="${w.toFixed(2)}" height="${h.toFixed(2)}"/>`;
    });
    bars += `<rect class="hit" x="${(i * step).toFixed(2)}" y="0" width="${step.toFixed(2)}" height="100"><title>${esc(tip)}</title></rect>`;
  });
  const grid = [0, 25, 50, 75, 100].map((g) => `<line class="g" x1="0" x2="100" y1="${g}" y2="${g}"/>`).join('');
  const yax = [1, 0.75, 0.5, 0.25, 0].map((f) => `<span>${esc(fmt(top * f))}</span>`).join('');
  // 横轴最多标 8 个日期，首尾必有。
  const every = Math.max(1, Math.ceil(days.length / 8));
  const xax = days.map((d, i) => `<span>${(i % every === 0 && days.length - 1 - i >= every) || i === days.length - 1 ? esc(d === q.today ? '今日' : d.slice(5).replace('-', '/')) : ''}</span>`).join('');
  const legend = series.map((s) => `<span><i class="${colorClass(s)}"></i>${esc(keyLabel(q.group, s.key))} <b>${esc(q.metric === 'cost' ? `约 ${fmt(s.total)}` : fmt(s.total))}</b></span>`).join('');
  const note = q.group === 'tokens' && q.metric === 'req' ? '<p class="muted">请求次数拆不出 token 种类，这里画的是 token 数。</p>' : '';
  return `<div class="plot ubars"><div class="yax">${yax}</div>
<svg class="line" viewBox="0 0 100 100" preserveAspectRatio="none" role="img" aria-label="消耗趋势">${grid}${bars}</svg>
<span></span><div class="xax ugrid" style="grid-template-columns:repeat(${days.length},1fr)">${xax}</div></div>
<div class="ulegend">${legend}</div>${note}`;
}

/** 会话的副标题：设备 · harness · 会话 id。 */
const sessionSub = (s) => `${esc(s.source)} · ${esc(HARNESS_LABEL[s.harness] || s.harness)} · <code>${esc(s.sid)}</code>`;

function wastePanel(view) {
  const { q, total } = view;
  const head = `<div class="title"><h2>浪费速览</h2>${tabs([['cold', '缓存未命中'], ['fat', '胖上下文']], q.waste, (k) => link(q, { waste: k }))}</div>`;
  if (q.waste === 'cold') {
    const items = view.cold.map((s) => `<div class="wrow"><div><b>${esc(s.project || '未归属项目')}</b>
<div class="muted">${s.cause ? `<span class="badge ${s.cause === 'idle' ? 'new' : 'warn'}">${esc(CAUSE_LABEL[s.cause])}</span> ` : ''}${sessionSub(s)} · 重算 ${esc(fmtTokens(s.coldTokens))}</div></div>
<div class="wnum"><b class="err">${s.priced ? `约 ${esc(fmtMoney(s.coldCost))}` : '未定价'}</b><span class="muted">${fmtInt(s.coldN)} 次冷启动</span></div></div>`).join('');
    const summary = total.coldN
      ? `<div class="wsum"><span>冷启动共 ${fmtInt(total.coldN)} 次${view.topCause ? ` · ${esc(CAUSE_LABEL[view.topCause])}为主` : ''}</span><b class="err">估算多花 约 ${esc(fmtMoney(total.coldCost))}</b></div>`
      : '';
    return `${head}${summary}${items || '<p class="muted">没有冷启动。</p>'}`;
  }
  const advice = { split: ['new', '建议拆新会话'], compact: ['warn', '建议压缩'] };
  const items = view.fat.map((s) => `<div class="wrow"><div><b>${esc(s.project || '未归属项目')}</b>
<div class="muted">${s.advice ? `<span class="badge ${advice[s.advice][0]}">${advice[s.advice][1]}</span> ` : ''}${sessionSub(s)}</div></div>
<div class="wnum"><b>${esc(fmtTokens(s.avgContext))}</b><span class="muted">${fmtInt(s.mainN)} 次请求 · ${s.priced ? `约 ${esc(fmtMoney(s.cost))}` : '未定价'}</span></div></div>`).join('');
  return `${head}<div class="wsum"><span>按主会话平均每次请求带的上下文排序</span><span class="muted">高轮次建议压缩</span></div>${items || '<p class="muted">没有主会话数据。</p>'}`;
}

function attribution(view, now) {
  const { q } = view;
  const filterFor = (key) => (q.dim === 'sh' ? { src: key.split('|')[0], h: key.split('|')[1] }
    : { [{ source: 'src', harness: 'h', model: 'm', project: 'p', agent: 'a' }[q.dim]]: key });
  const th = (key, label) => {
    const on = q.sort === key;
    const dir = on && q.dir === 'desc' ? 'asc' : 'desc';
    return `<th class="num"><a class="sort${on ? ' on' : ''}" href="${esc(link(q, { sort: key, dir }))}">${esc(label)} <span>${on ? (q.dir === 'desc' ? '↓' : '↑') : '⇅'}</span></a></th>`;
  };
  const rows = view.table.map((a) => {
    const [tone, text] = hitTone(a.hitRate);
    const up = q.dim === 'source' ? view.lastUpload.get(a.key) : null;
    const dot = up ? `<i class="dot${now - up < 2 * 3600 * 1000 ? ' live' : ''}" title="最近上传 ${esc(new Date(up).toISOString().replace('T', ' ').slice(0, 16))} UTC"></i>` : '';
    const cost = a.cost > 0 || !a.unpricedFresh ? `约 ${esc(fmtMoney(a.cost))}` : '<span class="badge warn">未定价</span>';
    const subNote = q.dim === 'agent' ? '' : `<div class="muted">子 ${esc(fmtPct(a.subFresh, a.fresh))}</div>`;
    return `<tr><td>${dot}<a href="${esc(link(q, filterFor(a.key)))}">${esc(keyLabel(q.dim, a.key))}</a></td>
<td class="num"><b>${esc(fmtTokens(a.total))}</b></td>
<td class="num">${esc(fmtTokens(a.fresh))}${subNote}</td>
<td class="num">${esc(fmtTokens(a.input))}</td>
<td class="num">${esc(fmtTokens(a.output))}</td>
<td class="num">写 ${esc(fmtTokens(a.cacheWrite))}<div class="muted">读 ${esc(fmtTokens(a.cacheRead))}</div></td>
<td class="num"><span class="badge ${tone}" title="${esc(text)}">${esc(fmtHit(a.hitRate))}</span></td>
<td class="num"><b>${cost}</b></td>
<td class="num">${fmtInt(a.requests)}</td>
<td class="num">${fmtInt(a.coldN)} 次</td></tr>`;
  }).join('');
  return `<div class="title"><h2>多维归因</h2>${tabs(DIMS.map((d) => [d, DIM_LABEL[d]]), q.dim, (k) => link(q, { dim: k }))}</div>
<div class="scroll"><table class="grid uattr"><tr><th>${esc(DIM_LABEL[q.dim])}</th>${th('total', '总 Token')}${th('fresh', '新计算')}${th('input', '输入')}${th('output', '输出')}${th('cache', '写 / 读缓存')}${th('hit', '命中率')}${th('cost', '折算费用')}${th('req', '请求')}${th('cold', '冷启动')}</tr>
${rows || '<tr><td colspan="10" class="muted">没有数据。</td></tr>'}</table></div>`;
}

function sessionTable(view) {
  const { q } = view;
  const top = view.sessions[0]?.cost || 0;
  const rows = view.sessions.map((s) => {
    // 横条相对榜首的费用（相对总额的话，上千个会话时每条都只剩一个点）。
    const share = top > 0 ? (s.cost / top) * 100 : 0;
    const cost = s.priced ? `约 ${esc(fmtMoney(s.cost))}` : '<span class="badge warn">未定价</span>';
    const when = s.firstDay === s.lastDay ? s.lastDay.slice(5) : `${s.firstDay.slice(5)} — ${s.lastDay.slice(5)}`;
    const [tone] = hitTone(s.hitRate);
    // 子任务：占这个会话费用（没单价时按新计算）的比例，加上花得最多的几类子代理。
    const subShare = s.priced ? fmtPct(s.subCost, s.cost) : fmtPct(s.subFresh, s.fresh);
    const names = s.agents.slice(0, 3).map((a) => `<a href="${esc(link(q, { a }))}">${esc(agentLabel(a))}</a>`).join(' · ')
      + (s.agents.length > 3 ? ` <span class="muted">等 ${s.agents.length} 类</span>` : '');
    const sub = s.subRequests
      ? `${esc(subShare)} <span class="muted">· ${fmtInt(s.subRequests)} 次</span><div class="uagents">${names}</div>`
      : s.legacy ? '<span class="muted" title="身份上线前上传的数据，主 / 子混在一起">旧数据</span>' : '<span class="muted">—</span>';
    return `<tr><td><b>${esc(s.project || '未归属项目')}</b>
<div class="muted">${sessionSub(s)} · ${esc(when)}</div></td>
<td class="umodels">${s.models.map((m) => esc(m)).join('<br>')}</td>
<td class="num">${fmtInt(s.requests)}</td>
<td class="num"><b>${esc(fmtTokens(s.fresh))}</b> <span class="muted">/ 读 ${esc(fmtTokens(s.cacheRead))}</span></td>
<td class="num"><span class="badge ${tone}">${esc(fmtHit(s.hitRate))}</span></td>
<td class="num"><b>${cost}</b>${s.unpricedFresh && s.priced ? ' <span class="muted">+未定价</span>' : ''}<div class="share"><i style="width:${Math.min(100, share).toFixed(1)}%"></i></div></td>
<td>${sub}</td>
<td class="num">${s.coldN ? `${fmtInt(s.coldN)} 次 <span class="muted">· 约 ${esc(fmtMoney(s.coldCost))}</span>` : '<span class="muted">—</span>'}</td></tr>`;
  }).join('');
  const more = view.sessionCount > view.sessions.length
    ? `<a href="${esc(link(q, { sess: 'all' }))}">显示全部 ${fmtInt(Math.min(view.sessionCount, DETAIL_LIMITS.sessionAll))} 个</a>`
    : q.sess === 'all' && view.sessionCount > DETAIL_LIMITS.sessionTop ? `<a href="${esc(link(q, { sess: 'top' }))}">只看前 ${DETAIL_LIMITS.sessionTop} 个</a>` : '';
  return `<div class="title"><h2>会话费用 <span class="more">${fmtInt(view.sessionCount)} 个会话 · 合计 约 ${esc(fmtMoney(view.sessionCost))} · 按费用从高到低 · 子任务算在发起它的会话里</span></h2>${more ? `<span>${more}</span>` : ''}</div>
<div class="scroll"><table class="grid usess"><tr><th>会话</th><th>模型</th><th class="num">请求</th><th class="num">新计算 / 缓存读</th><th class="num">命中率</th><th class="num">折算费用</th><th>子任务</th><th class="num">冷启动</th></tr>
${rows || '<tr><td colspan="8" class="muted">没有会话数据。</td></tr>'}</table></div>`;
}

function priceTable(view) {
  const num = (v) => `$${v >= 100 ? Math.round(v) : Number(v.toFixed(4))}`;
  const rows = view.models.map(({ model: m, price: p }) => (p
    ? `<tr><td>${esc(m)}</td><td>${num(p.p_in)}</td><td>${num(p.p_out)}</td><td>${num(p.p_cw)}</td><td>${num(p.p_cr)}</td><td>${esc(utcDateKey(p.updated_at))}</td></tr>`
    : `<tr><td>${esc(m)}</td><td colspan="5"><span class="badge warn">未定价</span> 不计入费用</td></tr>`)).join('');
  const n = view.unpriced.length;
  return `<details class="card" id="prices"${n ? ' open' : ''}><summary>模型定价（${view.models.length} 个模型${n ? `，${n} 个未定价` : ''}）</summary>
<div class="scroll"><table class="grid"><tr><th>模型</th><th>输入</th><th>输出</th><th>写缓存</th><th>读缓存</th><th>同步于（UTC）</th></tr>${rows}</table></div>
<p class="muted">单价是 USD / 百万 token，上传端从 models.dev 取。1 小时档的写缓存按 2 倍输入单价折算。</p></details>`;
}

/** KPI 下面那条 token 构成：输入 / 输出 / 写缓存 / 读缓存各占多少。 */
function composition(total) {
  const parts = [
    ['input', total.input, ''],
    ['output', total.output, ''],
    ['cw', total.cacheWrite, total.cacheWrite1h ? `（含 1 小时写缓存 ${fmtTokens(total.cacheWrite1h)}）` : ''],
    ['cr', total.cacheRead, ''],
  ];
  const bar = parts.filter(([, v]) => v > 0)
    .map(([k, v]) => `<i class="u${TOKEN_PARTS.indexOf(k)}" style="width:${((v / total.total) * 100).toFixed(3)}%" title="${esc(TOKEN_LABEL[k])} ${esc(fmtTokens(v))}"></i>`).join('');
  const legend = parts.map(([k, v, extra]) => `<span><i class="u${TOKEN_PARTS.indexOf(k)}"></i>${esc(TOKEN_LABEL[k])} <b>${esc(fmtTokens(v))}</b> <span class="muted">${esc(fmtPct(v, total.total))}${esc(extra)}</span></span>`).join('');
  return `<div class="ucomp"><div class="ucbar">${bar}</div><div class="ulegend">${legend}</div></div>`;
}

/**
 * /dev/usage 的页面主体（外层 layout 由 devconsole.js 包）。
 * @param {ReturnType<typeof buildUsageView>} view
 * @param {number} now
 * @returns {string}
 */
export function renderUsage(view, now) {
  const { q, total, options } = view;
  const rangeTabs = tabs(RANGES.filter((r) => r !== 'custom' || q.r === 'custom').map((r) => [r, RANGE_LABEL[r]]), q.r, (k) => link(q, { r: k }));
  const kindTabs = tabs(KIND_FILTER.map((k) => [k, KIND_LABEL[k]]), q.k, (k) => link(q, { k }));
  const select = (name, value, all, list, label) => `<select name="${name}" aria-label="${esc(all)}"><option value="">${esc(all)}</option>`
    + `${list.map((v) => `<option value="${esc(v)}"${v === value ? ' selected' : ''}>${esc(label(v))}</option>`).join('')}`
    // 当前筛的值不在这个范围的选项里（比如换了范围）：也列出来，不然提交表单会悄悄丢掉它。
    + `${value && !list.includes(value) ? `<option value="${esc(value)}" selected>${esc(label(value))}</option>` : ''}</select>`;
  const hidden = STATE_KEYS.filter((k) => k !== 'r' && q[k] !== DEFAULTS[k])
    .map((k) => `<input type="hidden" name="${k}" value="${esc(q[k])}">`).join('');
  // 项目用空串表示「未归属」，所以「全部项目」用一个不会和目录名撞的哨兵值；下面的 normalizeProjectParam 把它还原。
  const projSelect = `<select name="p" aria-label="全部项目"><option value="${ALL_PROJECTS}">全部项目</option>`
    + `${options.p.map((v) => `<option value="${esc(v)}"${v === q.p ? ' selected' : ''}>${esc(v || '未归属项目')}</option>`).join('')}</select>`;
  const filtered = q.src || q.h || q.m || q.a || q.k || q.p !== null;
  const filters = `<form method="get" action="/dev/usage" class="ufilter">${hidden}
${q.r !== 'custom' && q.r !== 'all' && q.r !== DEFAULTS.r ? `<input type="hidden" name="r" value="${esc(q.r)}">` : ''}
${q.r === 'all' ? '<input type="hidden" name="r" value="all">' : ''}
<input type="date" name="from" value="${esc(q.from)}" max="${esc(q.today)}" aria-label="开始日期">
<input type="date" name="to" value="${esc(q.to)}" max="${esc(q.today)}" aria-label="结束日期">
${select('src', q.src, '全部设备', options.src, (v) => v)}
${select('h', q.h, '全部 Harness', options.h, (v) => HARNESS_LABEL[v] || v)}
${select('m', q.m, '全部模型', options.m, (v) => v)}
${select('a', q.a, '全部身份', options.a, agentLabel)}
${projSelect}
<button class="small">筛选</button>${filtered ? `<a class="muted" href="${esc(link(q, { src: '', h: '', m: '', a: '', k: '', p: null }))}">清除筛选</a>` : ''}</form>`;

  const [tone, toneText] = hitTone(total.hitRate);
  const costMain = total.fresh === 0 ? '—' : total.cost > 0 || !total.unpricedFresh ? `约 ${esc(fmtMoney(total.cost))}` : '未定价';
  const kpi = (label, main, sub, extra = '') => `<div class="kpi"><span class="muted">${esc(label)}</span>${extra}<b>${main}</b><span class="muted">${sub}</span></div>`;
  const rangeBadge = `<span class="kbadge muted">${esc(q.r === 'custom' ? `${q.from} — ${q.to}` : RANGE_LABEL[q.r])}</span>`;
  const subPart = q.k ? '' : ` · 子任务占 ${esc(fmtPct(total.subFresh, total.fresh))}`;
  const kpis = `<div class="card ukpiwrap"><div class="kpis ukpis">
${kpi('总 Token', esc(fmtTokens(total.total)), `新计算 ${esc(fmtTokens(total.fresh))}${subPart}`, rangeBadge)}
${kpi('API 折算费用', costMain, total.unpricedFresh ? `另有 ${esc(fmtTokens(total.unpricedFresh))} 未定价未计入` : '已按最新单价表折算')}
${kpi('缓存命中率', `<span class="${tone === 'ok' ? 'up' : tone === 'new' ? 'err' : ''}">${esc(fmtHit(total.hitRate))}</span>`, `总请求 ${fmtInt(total.requests)} 次`, tone ? `<span class="badge ${tone} kbadge">${esc(toneText)}</span>` : '')}
${kpi('缓存未命中重算', esc(fmtTokens(total.coldTokens)), `估算多花 约 ${esc(fmtMoney(total.coldCost))} · ${fmtInt(total.coldN)} 次冷启动`)}
</div>${total.total > 0 ? composition(total) : ''}</div>`;

  const legacy = view.legacy
    ? '<p class="muted ulegacy">这个范围里有身份功能上线前上传的会话：它们的主会话和子任务混在一行，按身份筛选时不出现。上传端重传那几天就补齐了（<code>node tool/claude_usage_upload.mjs --days 60</code>）。</p>'
    : '';
  const body = view.empty
    ? '<div class="card"><p class="muted">这个范围内还没有上传数据。上传端：<code>node tool/claude_usage_upload.mjs</code>（计划任务见 <code>tool/install_claude_usage_upload.ps1</code>）。</p></div>'
    : `${kpis}
<div class="ucols">
<div class="card"><div class="title"><h2>消耗趋势</h2><span>${tabs(METRICS.map((m) => [m, METRIC_LABEL[m]]), q.metric, (k) => link(q, { metric: k }))}
${tabs(GROUPS.map((g) => [g, GROUP_LABEL[g]]), q.group, (k) => link(q, { group: k }))}</span></div>
${stackedBars(view)}</div>
<div class="card">${wastePanel(view)}</div>
</div>
<div class="card">${attribution(view, now)}</div>
<div class="card">${sessionTable(view)}</div>
${legacy}
${priceTable(view)}`;
  return `<div class="uwide"><div class="title"><h1>用量 <span class="more">统计范围：已上传明细的机器（含子代理与 workflow）· ${esc(q.from)} — ${esc(q.to)}（UTC）</span></h1><a class="ubtn" href="#prices">模型定价</a></div>
<div class="ubar">${rangeTabs}${filters}${kindTabs}</div>
${body}
<p class="muted foot">日期按 UTC。总 Token = 输入 + 输出 + 缓存写 + 缓存读；新计算 = 输入 + 缓存写 + 输出；命中率 = 缓存读 /（输入 + 缓存写 + 缓存读）。冷启动：一次回复重建的缓存超过 15k、且读到的缓存不到上一次上下文的一半（会话第一条不算）。身份：主会话，或子代理的类型（scout / worker / reviewer …），workflow 里的代理标「workflow」。会话费用逐模型按各自单价算，子任务算在发起它的会话里。口径参照 kitestring 的用量页。</p></div>`;
}

/** 「全部项目」在筛选表单里的取值（项目名本身可以是空串）。 */
export const ALL_PROJECTS = '*';

/** 表单提交的 p=* 表示不按项目筛：从查询串里去掉。 */
export function normalizeProjectParam(sp) {
  if (sp.get('p') === ALL_PROJECTS) sp.delete('p');
  return sp;
}

export const USAGE_STYLE = `
body:has(.uwide) header,main:has(.uwide){max-width:1320px}
.uwide h1 .more{font-weight:400;font-size:13px;color:var(--muted);margin-left:8px}
.ubar{display:flex;flex-wrap:wrap;gap:8px 12px;align-items:center;margin:10px 0}
.seg{display:inline-flex;flex-wrap:wrap;gap:2px;padding:3px;border:1px solid var(--line);border-radius:10px;background:var(--card);vertical-align:middle}
.seg a{padding:3px 11px;border-radius:7px;text-decoration:none;font-size:14px;color:var(--muted);white-space:nowrap}
.seg a.on{background:var(--line);color:var(--fg);font-weight:600}
.ufilter{display:flex;flex-wrap:wrap;gap:6px;align-items:center}
.ufilter select,.ufilter input{width:auto;max-width:220px;padding:5px 8px;font-size:14px}
.ufilter a{font-size:13px}
.ukpiwrap{padding:0;overflow:hidden}
.ukpis{grid-template-columns:repeat(auto-fit,minmax(210px,1fr));gap:0;margin:0}
.ukpis .kpi{position:relative;border:0;border-radius:0;border-right:1px solid var(--line);margin:0}
.ukpis .kpi:last-child{border-right:0}
.ukpis .kpi b{font-size:26px;margin:2px 0}
.ukpis .kpi>span{font-size:13px}
.kbadge{position:absolute;top:10px;right:12px;font-size:12px}
.ucomp{padding:10px 16px 12px;border-top:1px solid var(--line)}
.ucbar{display:flex;height:6px;border-radius:3px;overflow:hidden;background:var(--line)}
.ucbar i{display:block;height:100%}
.ucomp .ulegend{margin-top:8px}
.ucols{display:grid;grid-template-columns:minmax(0,3fr) minmax(0,2fr);gap:12px}
.ucols .card{margin:12px 0 0}
@media (max-width:860px){.ucols{grid-template-columns:minmax(0,1fr)}}
.uwide h2{margin:0}
.uwide .title{flex-wrap:wrap;margin-bottom:10px;gap:8px}
.ubars .yax,.ubars svg.line{height:320px}
.ugrid{display:grid;text-align:center}
.ugrid span{white-space:nowrap;overflow:visible}
.ulegend{display:flex;flex-wrap:wrap;gap:4px 16px;font-size:13px;color:var(--muted);margin-top:10px}
.ulegend b{color:var(--fg);font-variant-numeric:tabular-nums;font-weight:600}
.ulegend i{display:inline-block;width:10px;height:10px;border-radius:3px;vertical-align:baseline;margin-right:6px}
.u0{fill:#3b6fb0;background:#3b6fb0}.u1{fill:#3a8f67;background:#3a8f67}.u2{fill:#c98a00;background:#c98a00}
.u3{fill:#8b8780;background:#8b8780}.u4{fill:#7a5fa8;background:#7a5fa8}.ux{fill:#b4532a;background:#b4532a}
.wsum{display:flex;justify-content:space-between;gap:10px;padding:8px 10px;border:1px solid var(--line);border-radius:8px;font-size:14px;margin-bottom:6px}
.wrow{display:flex;justify-content:space-between;gap:12px;padding:9px 2px;border-bottom:1px solid var(--line)}
.wrow:last-child{border-bottom:0}
.wrow .muted{font-size:13px;margin-top:2px}
.wnum{text-align:right;white-space:nowrap}
.wnum span{display:block;font-size:13px}
.dot{display:inline-block;width:8px;height:8px;border-radius:50%;background:var(--muted);margin-right:8px}
.dot.live{background:var(--ok)}
.uwide .grid td{padding:9px 6px}
.uwide .grid td:first-child{color:var(--fg);width:auto}
.uwide .grid .num{text-align:right;white-space:nowrap;font-variant-numeric:tabular-nums}
.uwide .grid td.num .muted{font-size:12px}
.uwide .grid th a.sort{color:var(--muted);text-decoration:none;white-space:nowrap}
.uwide .grid th a.sort span{opacity:.6}
.uwide .grid th a.sort.on{color:var(--accent)}
.usess td:first-child .muted{font-size:13px;margin-top:2px}
.umodels{font-size:12px;color:var(--muted)}
.uagents{font-size:12px;margin-top:2px}
.share{height:3px;border-radius:2px;background:var(--line);margin-top:5px;width:110px;margin-left:auto}
.share i{display:block;height:100%;border-radius:2px;background:var(--accent)}
.ulegacy{font-size:13px}
.ubtn{padding:4px 12px;border:1px solid var(--line);border-radius:8px;font-size:14px;text-decoration:none;color:var(--fg);white-space:nowrap}
`;
