// Fushi 排行榜 / 公开书架 Worker（设计：docs/specs/2026-09-28-leaderboard-accounts.md）。
//
// 绑定：DB（D1 fushi-leaderboard）、MEDIA（R2 fushi-leaderboard-media）。
// secrets：ADMIN_USER / ADMIN_PASS；可选 FEEDBACK_CI_TOKEN（CI 回填反馈修复 / 发布；没配则 /v1/ci/** 一律 404）；
// 可选 vars：BANNED_WORDS。
//
// API（JSON；签名见 auth.js）：
//   POST   /v1/email/code               {email, purpose, lang?} 发邮箱验证码（email.js；永远 202）
//   POST   /v1/register                 {pubkey, nickname, email, code} 注册（验证码；幂等）
//   POST   /v1/login                    {pubkey, email, code}   新设备登录（绑定本机钥匙）
//   GET    /v1/me                        [签名]                  自己的账户
//   GET    /v1/me/devices                [签名]                  本账户已登录的设备
//   POST   /v1/me/devices                [签名] {pubkey, time, proof} 代已互联配对的新设备绑定钥匙（account.js addDevice）
//   DELETE /v1/me/devices/:keyId         [签名]                  解绑另一台设备
//   PATCH  /v1/me                        [签名] {nickname?, visibility?}
//   DELETE /v1/me                        [签名]                  删除账户与全部数据
//   PUT    /v1/me/avatar                 [签名] 图片字节
//   DELETE /v1/me/avatar                 [签名]
//   POST   /v1/shelf                     [签名] {reset?, put, remove, daily} 增量上报书架（shelf.js）
//   PUT    /v1/works/:id/cover[?h=dHash] [签名] 图片字节          提交封面缩略图（投票，cover_votes.js）
//   POST   /v1/works/:id/cover/vote      [签名] {hash[, check|confirm|mismatch]} | {url}  不带字节的封面投票 / 确认
//   GET    /v1/rank?metric&window&scope&limit&offset   [可选签名]
//   GET    /v1/works/popular?window&kind&limit&offset
//   GET    /v1/works/:id?limit&offset                   [可选签名]
//   GET    /v1/users/:id                                [可选签名]  用户卡片
//   GET    /v1/users/:id/shelf?status&kind&limit&offset [可选签名]
//   GET    /v1/friends                   [签名]                  好友 / 收到 / 发出的申请（social.js）
//   POST   /v1/friends/:id               [签名]                  申请或接受
//   DELETE /v1/friends/:id               [签名]                  删好友 / 撤回 / 拒绝
//   GET    /v1/blocks                    [签名]
//   POST   /v1/blocks/:id                [签名]                  屏蔽（同时删好友关系）
//   DELETE /v1/blocks/:id                [签名]
//   POST   /v1/reports                   [签名] {targetKind, targetId, reason}
//   GET    /img/<key>                                    R2 出图
//   /v1/feedback/**、/v1/dev/feedback/**                反馈与开发者处理（feedback.js 文件头）
//   /v1/ci/feedback/**                    [Bearer FEEDBACK_CI_TOKEN]  CI 回填修复 commit / 发布版本（同上）
//   /v1/decisions/**                      [Bearer 开发者个人密钥 fdk_…] 拍板台 JSON API（decisions_api.js 文件头）
//   /v1/agent/feedback/**                 [Bearer 反馈密钥 ffk_…，开发者 / 协查] 只读反馈 + 内部批改（feedback_api.js 文件头）
//   POST /v1/ci/usage                     [Bearer USAGE_UPLOAD_TOKEN] 上传 AI 额度消耗日汇总（ai_usage.js；没配 token 则 404）
//   POST /v1/ci/usage/detail              [Bearer USAGE_UPLOAD_TOKEN] 上传一台机器若干天的用量明细（ai_usage_detail.js；处理台 /dev/usage）
//   POST /v1/notices                       {v, p, c, l, id, h, k} 按构建信息取服务端下发的公告（notices.js）
//   GET  /v1/musickit/token                                Apple Music API developer token（musickit.js；没配 MUSICKIT_* 则 503）
//   GET  /musickit/  /musickit/bridge.js                   MusicKit JS 托管页 + 桥接脚本（musickit_page.js；Windows/Android 网页桥）
//   PUT/GET/DELETE /v1/srs-donations/:donorId  [Bearer donorKey] SRS 复习历史捐赠（srs_donations.js 文件头）；
//   /v1/admin/srs-donations[/feeds[/:id]] [Basic] 统计 / 签发 / 吊销长期 feed；GET /d/srs-donations/<token>/… feed 下载（token 即凭据）
//
// 开发者网页处理台（HTML，会话 Cookie；devconsole.js）：/dev/**
// 拍板台附件公开分享（无需登录，只读；decisions.js sharedFileResponse）：GET /share/f/<token>，撤销后 404
//
// 只读网页（HTML，匿名 + 边缘缓存；pages.js）：GET /u/:id、/w/:id、/rank?metric&window、/usage
//
// 成本控制（防 Cloudflare 超额计费）：读接口读快照 + 边缘缓存 + READ_LIMITER 按 IP 限流；
// 写接口增量、按账户限流、扣全局日预算（budget.js）；定时任务每 30 分钟刷新快照。

import { HttpError, errorResponse, json, parseJsonBytes, readBodyBytes } from './util.js';
import { SIG_WINDOW_MS, authenticate } from './auth.js';
import { LIMITS, hit, purgeRateLimits } from './ratelimit.js';
import { MAX_SHELF_BODY, applyShelfDelta, normalizeUpload } from './shelf.js';
import { deleteMedia, purgeBudgets, spend } from './budget.js';
import { refreshSnapshots } from './snapshots.js';
import { settlePendingCovers } from './cover_votes.js';
import {
  AVATAR_MAX_BYTES,
  COVER_MAX_BYTES,
  clearAvatar,
  serveImage,
  setAvatar,
  setWorkCover,
  voteWorkCover,
} from './media.js';
import { addDevice, deleteAccount, listDevices, login, register, removeDevice, selfView, updateProfile } from './account.js';
import { purgeEmailCodes, requestCode } from './email.js';
import { leaderboard, popularWorks, userCard, userShelf, workPage } from './views.js';
import { handleAdmin } from './admin.js';
import { listBlocks, listFriends, matchSocialWrite } from './social.js';
import { isPagePath, renderPage } from './pages.js';
import { issueMusicKitToken } from './musickit.js';
import { isMusicKitPagePath, renderMusicKitPage } from './musickit_page.js';
import { isFeedbackPath, purgeFeedbackAttachments, purgeFeedbackVideos, routeFeedback } from './feedback.js';
import { isDevConsolePath, purgeDevSessions, routeDevConsole } from './devconsole.js';
import { isDecisionsApiPath, routeDecisionsApi } from './decisions_api.js';
import { isFeedbackApiPath, routeFeedbackApi } from './feedback_api.js';
import { DECISION_SHARE_PATH, sharedFileResponse } from './decisions.js';
import { purgeInstallStats, recordPing, refreshInstallStatsSnapshot } from './installs.js';
import { refreshProjectStats } from './project_stats.js';
import { USAGE_LIMITS, recordAiUsage } from './ai_usage.js';
import { DETAIL_LIMITS, recordUsageDetail } from './ai_usage_detail.js';
import { NOTICE_LIMITS, handleNotices, purgeNoticeSeen } from './notices.js';
import { isSrsDonationPath, routeSrsDonations } from './srs_donations.js';

const HOUR = 3600 * 1000;
const JSON_BODY_MAX = 16 * 1024;
/** 心跳体很小（installId + 版本 + 平台 + 通道）。 */
const PING_BODY_MAX = 1024;
/** 小写操作（资料 / 好友 / 屏蔽 / 举报）按估算行数扣全局写入预算（含索引与防重放、限流记录）。 */
const SMALL_WRITE_ROWS = 8;
/** 一次封面投票的估算写入行数（投票行 + 两个候选计数 + 物化 + 索引 + 防重放 / 限流记录）。 */
const COVER_VOTE_WRITE_ROWS = 16;
/** 封面候选查询（{hash, check}）只写防重放与限流记录。 */
const COVER_CHECK_WRITE_ROWS = 4;
const ID = '([A-Za-z0-9_-]{1,32})';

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

/** 只属于签名者本人的读接口：必须签名，结果随人变，从不进边缘缓存。 */
const SELF_READS = {
  '/v1/me': async (_env, viewer) => selfView(viewer),
  '/v1/friends': listFriends,
  '/v1/blocks': listBlocks,
  '/v1/me/devices': listDevices,
};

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

async function readRoute(env, url, viewer, now) {
  const path = url.pathname;
  let m;
  if (path === '/v1/rank') return json(await leaderboard(env, url, viewer, now));
  if (path === '/v1/works/popular') return json(await popularWorks(env, url, now));
  if ((m = new RegExp(`^/v1/works/${ID}$`).exec(path))) return json(await workPage(env, m[1], url, viewer));
  if ((m = new RegExp(`^/v1/users/${ID}$`).exec(path))) return json(await userCard(env, m[1], viewer, now));
  if ((m = new RegExp(`^/v1/users/${ID}/shelf$`).exec(path))) return json(await userShelf(env, m[1], url, viewer));
  throw new HttpError(404, 'not_found');
}

async function route(request, env, now, ctx) {
  const url = new URL(request.url);
  const path = url.pathname;
  const method = request.method;
  let m;

  if (method === 'GET' && path === '/v1/health') return json({ ok: true });

  if (path.startsWith('/admin/api/')) {
    const bytes = method === 'POST' ? await readBodyBytes(request, JSON_BODY_MAX) : new Uint8Array();
    const body = bytes.length ? parseJsonBytes(bytes) : {};
    return handleAdmin(env, request, path, body, now);
  }

  // ---- 安装统计心跳（installs.js）：无账户；可带安装证明（签名 + PoW，验过记已验证）；
  //      按 IP 过 AUTH_LIMITER，全局再由 'ping' 日预算兜底 ----
  if (method === 'POST' && path === '/v1/ping') {
    await bindingLimit(env.AUTH_LIMITER, request);
    const bytes = await readBodyBytes(request, PING_BODY_MAX);
    await recordPing(env, request, bytes, parseJsonBytes(bytes), now);
    return new Response(null, { status: 204, headers: { 'Cache-Control': 'no-store' } });
  }

  // ---- 服务端公告（notices.js）：无账户；与心跳一样按 IP 过 AUTH_LIMITER，计数写入另有 'notices' 日预算 ----
  if (method === 'POST' && path === '/v1/notices') {
    await bindingLimit(env.AUTH_LIMITER, request);
    const bytes = await readBodyBytes(request, NOTICE_LIMITS.maxBodyBytes);
    return handleNotices(env, request, parseJsonBytes(bytes), now);
  }

  // ---- AI 额度消耗上传（ai_usage.js）：Bearer USAGE_UPLOAD_TOKEN；没配 token 时 404 ----
  if (method === 'POST' && path === '/v1/ci/usage') {
    await bindingLimit(env.AUTH_LIMITER, request);
    const bytes = await readBodyBytes(request, USAGE_LIMITS.maxBodyBytes);
    return json(await recordAiUsage(env, request, parseJsonBytes(bytes), now));
  }
  // 明细（处理台 /dev/usage；ai_usage_detail.js）：同一个 token，一次一台机器若干天。
  if (method === 'POST' && path === '/v1/ci/usage/detail') {
    await bindingLimit(env.AUTH_LIMITER, request);
    const bytes = await readBodyBytes(request, DETAIL_LIMITS.maxBodyBytes);
    return json(await recordUsageDetail(env, request, parseJsonBytes(bytes), now));
  }

  // ---- Apple Music developer token（musickit.js）：无账户，按 IP 过 READ_LIMITER；不进边缘缓存 ----
  if (method === 'GET' && path === '/v1/musickit/token') {
    await bindingLimit(env.READ_LIMITER, request);
    return json(await issueMusicKitToken(env, now), 200, { 'Cache-Control': 'no-store' });
  }

  // ---- MusicKit JS 托管页（musickit_page.js）：静态内容，按 IP 过 READ_LIMITER ----
  if (method === 'GET' && isMusicKitPagePath(path)) {
    await bindingLimit(env.READ_LIMITER, request);
    return renderMusicKitPage(path);
  }

  // ---- 拍板台附件公开分享（decisions.js）：无账户，凭链接里的 token 只读一个附件；按 IP 过 READ_LIMITER，不缓存 ----
  if (method === 'GET' && path.startsWith(DECISION_SHARE_PATH)) {
    await bindingLimit(env.READ_LIMITER, request);
    return sharedFileResponse(env, path.slice(DECISION_SHARE_PATH.length));
  }

  // ---- 拍板台 JSON API（decisions_api.js）：Bearer 开发者个人密钥；按 IP 过 READ_LIMITER，不进边缘缓存 ----
  if (isDecisionsApiPath(path)) {
    await bindingLimit(env.READ_LIMITER, request);
    return routeDecisionsApi(request, env, url, now);
  }

  // ---- SRS 复习历史捐赠（srs_donations.js）：Bearer donorKey / 管理 Basic / feed token；写入口按 IP 过 AUTH_LIMITER，
  //      读（含 feed 下载）过 READ_LIMITER；一律不进边缘缓存 ----
  if (isSrsDonationPath(path)) {
    await bindingLimit(method === 'GET' ? env.READ_LIMITER : env.AUTH_LIMITER, request);
    const res = await routeSrsDonations(request, env, url, now, clientIp(request));
    if (res) return res;
    throw new HttpError(404, 'not_found');
  }

  // ---- 反馈 JSON API（feedback_api.js）：Bearer 反馈密钥（开发者 / 协查）；按 IP 过 READ_LIMITER，不进边缘缓存 ----
  if (isFeedbackApiPath(path)) {
    await bindingLimit(env.READ_LIMITER, request);
    return routeFeedbackApi(request, env, url, now);
  }

  // ---- 反馈、开发者处理与 CI 回填：凭据各不相同（ticket / 签名 / Bearer），一律不进边缘缓存 ----
  if (isFeedbackPath(path)) {
    const submit = method === 'POST' && path === '/v1/feedback';
    await bindingLimit(submit ? env.AUTH_LIMITER : env.READ_LIMITER, request);
    const res = await routeFeedback(request, env, url, now, {
      ip: clientIp(request),
      readBody: (max) => readBodyBytes(request, max),
      parse: parseJsonBytes,
      auth: (bytes, opts) => authenticate(request, env, bytes, now, opts),
      ctx,
    });
    if (res) return res;
    throw new HttpError(404, 'not_found');
  }
  if (isDevConsolePath(path)) {
    const login = method === 'POST' && (path === '/dev/code' || path === '/dev/login');
    await bindingLimit(login ? env.AUTH_LIMITER : env.READ_LIMITER, request);
    return routeDevConsole(request, env, url, now, ctx, clientIp(request));
  }

  if (method === 'POST' && (path === '/v1/email/code' || path === '/v1/login' || path === '/v1/register')) {
    await bindingLimit(env.AUTH_LIMITER, request);
  }
  if (method === 'POST' && path === '/v1/email/code') {
    const bytes = await readBodyBytes(request, JSON_BODY_MAX);
    await requestCode(env, clientIp(request), parseJsonBytes(bytes), now, ctx);
    return json({ sent: true }, 202);
  }
  if (method === 'POST' && path === '/v1/login') {
    await hit(env, `login:${clientIp(request)}`, HOUR, LIMITS.registerPerIpHour * 4, now);
    const bytes = await readBodyBytes(request, JSON_BODY_MAX);
    return json(await login(env, request, parseJsonBytes(bytes), bytes, now));
  }
  if (method === 'POST' && path === '/v1/register') {
    await hit(env, `register:${clientIp(request)}`, HOUR, LIMITS.registerPerIpHour, now);
    const bytes = await readBodyBytes(request, JSON_BODY_MAX);
    const res = await register(env, request, parseJsonBytes(bytes), bytes, now);
    return json(res.account, res.created ? 201 : 200);
  }

  // ---- 读接口：签名可选（带了就按观看者身份套好友/屏蔽规则） ----
  if (method === 'GET') {
    await bindingLimit(env.READ_LIMITER, request);
    // 图片：缓存键只用路径（加查询串绕不过缓存直读 R2）。
    if (path.startsWith('/img/')) return serveImage(env, path.slice(5), `${url.origin}${url.pathname}`, ctx);
    const canon = canonicalReadUrl(url);
    // 分享落地页：浏览器不签名，一律按匿名观看者渲染（带了签名头也忽略），同样走边缘缓存。
    if (isPagePath(path)) return cachedRead(canon.toString(), ctx, () => renderPage(env, canon, now));
    const own = Object.hasOwn(SELF_READS, path) ? SELF_READS[path] : null;
    if (own) {
      // 本人接口：钥匙不存在就 401 unknown_account，客户端据此退出本机登录。
      return json(await own(env, await authenticate(request, env, new Uint8Array(), now)));
    }
    // 公开读：钥匙已失效（设备被解绑 / 账户在别处删除）按匿名处理，别让榜单整个读不了。
    const viewer = await authenticate(request, env, new Uint8Array(), now, { optional: true, unknownAsAnonymous: true });
    // 匿名读是同一份公开数据：边缘缓存一分钟，挡住反复刷榜单造成的全表扫描。
    // 带签名的请求结果随观看者变（好友 / 屏蔽 / 我的名次），不缓存。
    return viewer
      ? readRoute(env, canon, viewer, now)
      : cachedRead(canon.toString(), ctx, () => readRoute(env, canon, null, now));
  }

  // ---- 写接口：一律签名 + 防重放；先按设备钥匙过 ACCOUNT_LIMITER，再碰 D1 ----
  await bindingLimit(env.ACCOUNT_LIMITER, request, `acct:${request.headers.get('X-Fushi-Account') || clientIp(request)}`);
  if (method === 'DELETE' && (m = new RegExp(`^/v1/me/devices/${ID}$`).exec(path))) {
    const bytes = await readBodyBytes(request, JSON_BODY_MAX);
    const account = await authenticate(request, env, bytes, now, { mutating: true });
    await hit(env, `social:${account.id}`, HOUR, LIMITS.socialWritePerHour, now);
    await removeDevice(env, account, m[1]);
    return new Response(null, { status: 204 });
  }
  if (method === 'POST' && path === '/v1/me/devices') {
    const bytes = await readBodyBytes(request, JSON_BODY_MAX);
    const account = await authenticate(request, env, bytes, now, { mutating: true });
    await hit(env, `link:${account.id}`, HOUR, LIMITS.deviceLinkPerHour, now);
    await spend(env, 'write_rows', SMALL_WRITE_ROWS, now);
    const res = await addDevice(env, account, parseJsonBytes(bytes), now);
    return json(res.account, res.created ? 201 : 200);
  }
  if (method === 'POST' && path === '/v1/shelf') {
    const bytes = await readBodyBytes(request, MAX_SHELF_BODY);
    const account = await authenticate(request, env, bytes, now, { mutating: true });
    await hit(env, `shelf:${account.id}`, HOUR, LIMITS.shelfUploadPerHour, now);
    const upload = normalizeUpload(parseJsonBytes(bytes), now);
    const res = await applyShelfDelta(env, account, account.keyId, upload, now);
    await deleteMedia(env, res.coverKeys);
    return json({ works: res.works, shelfCount: res.shelfCount });
  }
  if (path === '/v1/me/avatar' && (method === 'PUT' || method === 'DELETE')) {
    const bytes = await readBodyBytes(request, AVATAR_MAX_BYTES);
    const account = await authenticate(request, env, bytes, now, { mutating: true });
    await hit(env, `media:${account.id}`, HOUR, LIMITS.mediaUploadPerHour, now);
    if (method === 'DELETE') {
      await clearAvatar(env, account);
      return json({ avatar: null });
    }
    return json({ avatar: `/img/${await setAvatar(env, account, bytes, now)}` });
  }
  if (method === 'PUT' && (m = new RegExp(`^/v1/works/${ID}/cover$`).exec(path))) {
    const bytes = await readBodyBytes(request, COVER_MAX_BYTES);
    const account = await authenticate(request, env, bytes, now, { mutating: true });
    await hit(env, `media:${account.id}`, HOUR, LIMITS.mediaUploadPerHour, now);
    await spend(env, 'write_rows', COVER_VOTE_WRITE_ROWS, now);
    // h 在查询串里：查询串计入签名（auth.js signingString），中途改不了。
    return json(await setWorkCover(env, account, m[1], bytes, now, url.searchParams.get('h')));
  }
  if (method === 'POST' && (m = new RegExp(`^/v1/works/${ID}/cover/vote$`).exec(path))) {
    const bytes = await readBodyBytes(request, JSON_BODY_MAX);
    const account = await authenticate(request, env, bytes, now, { mutating: true });
    await hit(env, `cover:${account.id}`, HOUR, LIMITS.coverVotePerHour, now);
    const body = parseJsonBytes(bytes);
    // check 只读不写票（确认票流程的第一步，每部作品一次），只计防重放 / 限流那几行。
    const checkOnly = body !== null && typeof body === 'object' && body.check === true;
    await spend(env, 'write_rows', checkOnly ? COVER_CHECK_WRITE_ROWS : COVER_VOTE_WRITE_ROWS, now);
    return json(await voteWorkCover(env, account, m[1], body, now));
  }
  const social = matchSocialWrite(method, path);
  if (social) {
    const bytes = await readBodyBytes(request, JSON_BODY_MAX);
    const account = await authenticate(request, env, bytes, now, { mutating: true });
    await hit(env, `social:${account.id}`, HOUR, LIMITS.socialWritePerHour, now);
    await spend(env, 'write_rows', SMALL_WRITE_ROWS, now);
    return social(env, account, bytes, now);
  }
  if (path === '/v1/me' && (method === 'PATCH' || method === 'DELETE')) {
    const bytes = await readBodyBytes(request, JSON_BODY_MAX);
    const account = await authenticate(request, env, bytes, now, { mutating: true });
    if (method === 'DELETE') {
      await deleteAccount(env, account);
      return new Response(null, { status: 204 });
    }
    await hit(env, `social:${account.id}`, HOUR, LIMITS.socialWritePerHour, now);
    await spend(env, 'write_rows', SMALL_WRITE_ROWS, now);
    return json(await updateProfile(env, account, parseJsonBytes(bytes)));
  }
  throw new HttpError(404, 'not_found');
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
