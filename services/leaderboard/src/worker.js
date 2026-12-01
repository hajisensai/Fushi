// Fushi 排行榜 / 公开书架 Worker（设计：docs/specs/2026-09-28-leaderboard-accounts.md）。
//
// 绑定：DB（D1 fushi-leaderboard）、MEDIA（R2 fushi-leaderboard-media）。
// secrets：ADMIN_USER / ADMIN_PASS；可选 FEEDBACK_CI_TOKEN（CI 回填反馈修复 / 发布；没配则 /v1/ci/** 一律 404）；
// 可选 vars：BANNED_WORDS。
//
// 路由：全部接口（方法、路径、限流档、边缘缓存、凭据、角色）登记在 routes.js 的 ROUTES 一张表里，本文件只有
// 按表执行的分发器（匹配 → 限流 → Origin 校验 → 读体 → 鉴权 → 角色 → 缓存 → 处理函数）。接口一览由表生成：
// `node services/leaderboard/scripts/routes_doc.mjs`；凭据类型与失败语义见 credentials.js，角色见 roles.js。
//
// 成本控制（防 Cloudflare 超额计费）：读接口读快照 + 边缘缓存 + READ_LIMITER 按 IP 限流；
// 写接口增量、按账户限流、扣全局日预算（budget.js）；定时任务每 30 分钟刷新快照。

import { HttpError, errorResponse, json, readBodyBytes } from './util.js';
import { SIG_WINDOW_MS, authenticate } from './auth.js';
import { purgeRateLimits } from './ratelimit.js';
import { deleteMedia, purgeBudgets } from './budget.js';
import { refreshSnapshots } from './snapshots.js';
import { settlePendingCovers } from './cover_votes.js';
import { purgeEmailCodes } from './email.js';
import { purgeFeedbackAttachments, purgeFeedbackVideos } from './feedback.js';
import { purgeDevSessions } from './devconsole.js';
import { purgeInstallStats, refreshInstallStatsSnapshot } from './installs.js';
import { refreshProjectStats } from './project_stats.js';
import { purgeNoticeSeen } from './notices.js';
import { findRoute } from './router.js';
import { requireRoles } from './roles.js';
import { AUTH_RESOLVERS, ROUTES } from './routes.js';
import { CREDENTIALS } from './credentials.js';

const HOUR = 3600 * 1000;

function configMissing(env) {
  return !env.DB || !env.MEDIA;
}

/**
 * 限流用的客户端键。IPv6 按 /64 聚合：一台机器通常就有整个 /64，逐地址计数等于没限。
 */
export function clientIp(request) {
  const ip = request.headers.get('CF-Connecting-IP') || 'unknown';
  if (!ip.includes(':')) return ip;
  const full = ip.includes('::')
    ? (() => {
      const [head, tail] = ip.split('::');
      const h = head ? head.split(':') : [];
      const t = tail ? tail.split(':') : [];
      return [...h, ...Array(8 - h.length - t.length).fill('0'), ...t];
    })()
    : ip.split(':');
  return `${full.slice(0, 4).map((x) => x.toLowerCase().replace(/^0+(?=.)/, '')).join(':')}::/64`;
}

/**
 * Workers Rate Limiting binding（不占 D1，在任何 D1 读写之前挡掉超额请求）：
 *   READ_LIMITER   读接口，按 IP（IPv6 /64）；
 *   AUTH_LIMITER   未鉴权写入口（发码 / 注册 / 登录），按 IP——压住单个来源的 D1 写入速率
 *                  （全局上限仍靠 D1 日预算兜底：换大量 IP 的来源能绕过按 IP 的限流）；
 *   ACCOUNT_LIMITER 签名写接口，按请求头里的设备钥匙 id——否则一个账户的超额请求在被 D1 计数
 *                  拒掉之前已经各写了防重放 / 限流记录，写入放大没有上界。
 */
async function bindingLimit(limiter, request, key = clientIp(request)) {
  if (!limiter) return;
  const { success } = await limiter.limit({ key });
  if (!success) throw new HttpError(429, 'rate_limited');
}

/** 各读接口认的查询参数；缓存键与计算都只用这些（加无关参数绕不过边缘缓存）。 */
const READ_PARAMS = ['metric', 'window', 'scope', 'kind', 'status', 'limit', 'offset', 'cursor'];

export function canonicalReadUrl(url) {
  const out = new URL(url.origin + url.pathname);
  for (const k of READ_PARAMS) {
    const v = url.searchParams.get(k);
    if (v !== null) out.searchParams.set(k, v);
  }
  return out;
}

const READ_CACHE_SECONDS = 60;

async function cachedRead(key, ctx, compute) {
  const cache = typeof caches !== 'undefined' ? caches.default : null;
  if (!cache) return compute();
  const hitRes = await cache.match(key);
  if (hitRes) return hitRes;
  const res = await compute();
  if (res.status === 200) {
    const stored = new Response(res.body, res);
    stored.headers.set('Cache-Control', `public, max-age=${READ_CACHE_SECONDS}`);
    const copy = stored.clone();
    const put = cache.put(key, copy);
    if (ctx && ctx.waitUntil) ctx.waitUntil(put);
    else await put;
    return stored;
  }
  return res;
}

/** 各限流档对应的 binding 与计数键。 */
const LIMITERS = {
  read: (request, env) => bindingLimit(env.READ_LIMITER, request),
  auth: (request, env) => bindingLimit(env.AUTH_LIMITER, request),
  account: (request, env) =>
    bindingLimit(env.ACCOUNT_LIMITER, request, `acct:${request.headers.get('X-Fushi-Account') || clientIp(request)}`),
  none: async () => {},
};

/**
 * 同站表单 POST 必须带本站 Origin（处理台的 CSRF 防线，路由 origin: true）。依赖处理台 html() 的
 * Referrer-Policy 不是 no-referrer（见 devconsole.js）。
 */
function checkOrigin(request, url) {
  const origin = request.headers.get('Origin');
  if (!origin || origin !== url.origin) throw new HttpError(403, 'bad_origin');
}

/**
 * 按 routes.js 的路由表执行一次请求。
 * @param {Request} request
 * @param {any} env
 * @param {number} now
 * @param {any} ctx
 * @returns {Promise<Response>}
 */
async function route(request, env, now, ctx) {
  const rawUrl = new URL(request.url);
  const method = request.method;
  const found = findRoute(ROUTES, method, rawUrl.pathname);
  if (!found) throw new HttpError(404, 'not_found');
  const { route: r, params } = found;
  await LIMITERS[r.limiter](request, env);
  if (r.origin && method === 'POST') checkOrigin(request, rawUrl);
  const c = {
    request,
    env,
    now,
    ctx,
    params,
    ip: clientIp(request),
    // 边缘缓存的读：缓存键与计算都只用规范化 URL（加无关参数绕不过缓存）。
    url: r.cache === 'edge' ? canonicalReadUrl(rawUrl) : rawUrl,
    bytes: null,
    account: null,
    readBody: (max) => readBodyBytes(request, max),
    auth: (bytes, opts) => authenticate(request, env, bytes, now, opts),
  };
  // 签名覆盖请求体的凭据要先读体再验；其余凭据先验，不对就不读体。
  const signsBody = CREDENTIALS[r.auth].signsBody === true;
  if (r.body !== undefined && signsBody) c.bytes = await readBodyBytes(request, r.body);
  const resolve = AUTH_RESOLVERS[r.auth];
  if (resolve) {
    const resolved = await resolve(c);
    if (resolved instanceof Response) return resolved;
    c.account = resolved ?? null;
  }
  if (r.body !== undefined && !signsBody) c.bytes = await readBodyBytes(request, r.body);
  // 默认拒绝：要求角色的凭据一律验角色（路由没写 roles 时按空表拒；checkRouteCredentials 已在加载时拦下）。
  if (CREDENTIALS[r.auth].requiresRoles) requireRoles(c.account, r.roles ?? []);
  // 匿名读是同一份公开数据：边缘缓存一分钟；带签名的结果随观看者变，不缓存。
  if (r.cache === 'edge' && !c.account) return cachedRead(c.url.toString(), ctx, () => r.handler(c));
  return r.handler(c);
}

export default {
  async fetch(request, env, ctx) {
    if (configMissing(env)) return json({ error: 'not_configured' }, 503);
    try {
      return await route(request, env, Date.now(), ctx);
    } catch (e) {
      return errorResponse(e);
    }
  },
  async scheduled(_event, env) {
    const now = Date.now();
    await refreshSnapshots(env, now);
    await purgeRateLimits(env, now - 2 * 24 * HOUR, now - 2 * SIG_WINDOW_MS);
    await purgeBudgets(env, now);
    await purgeEmailCodes(env, now);
    await purgeDevSessions(env, now);
    await purgeFeedbackAttachments(env, now);
    await purgeFeedbackVideos(env, now);
    await purgeInstallStats(env, now);
    await purgeNoticeSeen(env, now);
    // 安装统计快照：按 INSTALL_LIMITS.snapshotEveryMs 节流，不到期只读一行就返回（迁移 0021）。
    await refreshInstallStatsSnapshot(env, now);
    // 冷却期到期、没有新票的封面挑战者（cover_votes.js 文件头「替换门槛」）。
    await deleteMedia(env, (await settlePendingCovers(env.DB, now)).released);
    // 放最后：要等外部 API（GitHub / Cloudflare），按自己的间隔节流，失败只记状态不抛。
    await refreshProjectStats(env, now);
  },
};

export { route };
