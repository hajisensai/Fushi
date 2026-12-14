// Worker 的唯一路由表：每条路由声明匹配条件、限流档、边缘缓存、凭据类型、角色与处理函数（形状见
// router.js），worker.js 的分发器按表执行。新增接口只在这里（或它汇总的模块表里）加一条；
// test/routes.test.js 遍历整张表，断言每条都声明了限流、缓存、凭据（且凭据在 credentials.js 有失败
// 语义登记），文档由 describeRoutes(ROUTES) 生成（node scripts/routes_doc.mjs）。
//
// 顺序即优先级：先匹配的先赢。各组末尾的 ANY 兜底条目保持「整组先过限流 / 凭据、再 404」的既有语义。

import { HttpError, json, parseJsonBytes } from './util.js';
import { ANY } from './router.js';
import { HOUR, LIMITS, hit } from './ratelimit.js';
import { MAX_SHELF_BODY, applyShelfDelta, normalizeUpload } from './shelf.js';
import { deleteMedia, spend } from './budget.js';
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
import { requestCode } from './email.js';
import { leaderboard, popularWorks, userCard, userShelf, workPage } from './views.js';
import { checkBasicAuth, handleAdmin } from './admin.js';
import { addFriend, blockAccount, fileReport, listBlocks, listFriends, removeFriend, unblockAccount } from './social.js';
import { PAGE_PATH_RE, renderPage } from './pages.js';
import { issueMusicKitToken } from './musickit.js';
import { MUSICKIT_PAGE_RE, renderMusicKitPage } from './musickit_page.js';
import { FEEDBACK_ROUTES } from './feedback.js';
import { DEV_CONSOLE_ROUTES, devSessionAuth } from './devconsole.js';
import { DECISIONS_API_ROUTES, decisionKeyAccount } from './decisions_api.js';
import { FEEDBACK_API_ROUTES, feedbackKeyAccount } from './feedback_api.js';
import { DECISION_SHARE_PATH, sharedFileResponse } from './decisions.js';
import { recordPing } from './installs.js';
import { USAGE_LIMITS, recordAiUsage } from './ai_usage.js';
import { DETAIL_LIMITS, recordUsageDetail } from './ai_usage_detail.js';
import { NOTICE_LIMITS, handleNotices } from './notices.js';
import { SRS_DONATION_ROUTES } from './srs_donations.js';
import { checkRouteCredentials, requireEnvToken } from './credentials.js';
import { echoClientIp } from './ip_echo.js';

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
const NO_STORE = Object.freeze({ 'Cache-Control': 'no-store' });

const noContent = () => new Response(null, { status: 204 });
const notFound = () => {
  throw new HttpError(404, 'not_found');
};
const body = (c) => parseJsonBytes(c.bytes);

/** 签名写接口：先按设备钥匙过 ACCOUNT_LIMITER，再读体、验签（防重放）。 */
const write = (max) => ({ limiter: 'account', cache: 'none', auth: 'signature', body: max });
/** 签名小写操作（资料 / 好友 / 屏蔽 / 举报）：每账户每小时限次 + 扣全局写入预算。 */
const socialWrite = (handler) => async (c) => {
  await hit(c.env, `social:${c.account.id}`, HOUR, LIMITS.socialWritePerHour, c.now);
  await spend(c.env, 'write_rows', SMALL_WRITE_ROWS, c.now);
  return handler(c);
};
/** 公开读：可选签名（带了就按观看者身份套好友 / 屏蔽规则），匿名读进边缘缓存。 */
const publicRead = { limiter: 'read', cache: 'edge', auth: 'signatureOptional' };
/** 只属于签名者本人的读：必须签名，结果随人变，从不进边缘缓存。 */
const selfRead = { limiter: 'read', cache: 'none', auth: 'signature' };

/** @type {ReadonlyArray<import('./router.js').Route>} */
const HEAD_ROUTES = [
  {
    method: 'GET', path: '/v1/health', limiter: 'none', cache: 'none', auth: 'none', doc: '存活探测',
    handler: () => json({ ok: true }),
  },
  {
    method: 'GET', path: '/v1/ip', limiter: 'read', cache: 'none', auth: 'none',
    doc: '回显来源 IP（App 互联网络检测；不落库、不记日志、不缓存）',
    handler: (c) => echoClientIp(c.request),
  },
  {
    method: ANY, path: { prefix: '/admin/api/' }, limiter: 'none', cache: 'none', auth: 'basicAdmin',
    doc: '管理接口（admin.js / notices.js handleNoticesAdmin）',
    handler: async (c) => {
      const bytes = c.request.method === 'POST' ? await c.readBody(JSON_BODY_MAX) : new Uint8Array();
      return handleAdmin(c.env, c.request, c.url.pathname, bytes.length ? parseJsonBytes(bytes) : {}, c.now);
    },
  },
  {
    method: 'POST', path: '/v1/ping', limiter: 'auth', cache: 'none', auth: 'none', body: PING_BODY_MAX,
    doc: '安装统计心跳（可带安装证明；全局再由 ping 日预算兜底）',
    handler: async (c) => {
      await recordPing(c.env, c.request, c.bytes, body(c), c.now);
      return new Response(null, { status: 204, headers: NO_STORE });
    },
  },
  {
    method: 'POST', path: '/v1/notices', limiter: 'auth', cache: 'none', auth: 'none', body: NOTICE_LIMITS.maxBodyBytes,
    doc: '按构建信息取服务端下发的公告', handler: (c) => handleNotices(c.env, c.request, body(c), c.now),
  },
  {
    method: 'POST', path: '/v1/ci/usage', limiter: 'auth', cache: 'none', auth: 'usageToken', body: USAGE_LIMITS.maxBodyBytes,
    doc: '上传 AI 额度消耗日汇总（ai_usage.js）', handler: async (c) => json(await recordAiUsage(c.env, body(c), c.now)),
  },
  {
    method: 'POST', path: '/v1/ci/usage/detail', limiter: 'auth', cache: 'none', auth: 'usageToken', body: DETAIL_LIMITS.maxBodyBytes,
    doc: '上传一台机器若干天的用量明细（ai_usage_detail.js；处理台 /dev/usage）',
    handler: async (c) => json(await recordUsageDetail(c.env, body(c), c.now)),
  },
  {
    method: 'GET', path: '/v1/musickit/token', limiter: 'read', cache: 'none', auth: 'none',
    doc: 'Apple Music API developer token（没配 MUSICKIT_* 则 503）',
    handler: async (c) => json(await issueMusicKitToken(c.env, c.now), 200, NO_STORE),
  },
  {
    method: 'GET', path: MUSICKIT_PAGE_RE, limiter: 'read', cache: 'none', auth: 'none',
    doc: 'MusicKit JS 托管页 + 桥接脚本（Windows / Android 网页桥）', handler: (c) => renderMusicKitPage(c.url.pathname),
  },
  {
    method: 'GET', path: { prefix: DECISION_SHARE_PATH }, limiter: 'read', cache: 'none', auth: 'linkToken',
    doc: '拍板台附件公开分享（撤销后 404）', handler: (c) => sharedFileResponse(c.env, c.params[0]),
  },
];

/** 注册 / 登录入口：按 IP 过 AUTH_LIMITER，再按 IP 计小时次数。 */
const ACCOUNT_ENTRY_ROUTES = [
  {
    method: 'POST', path: '/v1/email/code', limiter: 'auth', cache: 'none', auth: 'none', body: JSON_BODY_MAX,
    doc: '发邮箱验证码（永远 202）',
    handler: async (c) => {
      await requestCode(c.env, c.ip, body(c), c.now, c.ctx);
      return json({ sent: true }, 202);
    },
  },
  {
    method: 'POST', path: '/v1/login', limiter: 'auth', cache: 'none', auth: 'keyProof', body: JSON_BODY_MAX,
    doc: '新设备登录（绑定本机钥匙）',
    handler: async (c) => {
      await hit(c.env, `login:${c.ip}`, HOUR, LIMITS.registerPerIpHour * 4, c.now);
      return json(await login(c.env, c.request, body(c), c.bytes, c.now));
    },
  },
  {
    method: 'POST', path: '/v1/register', limiter: 'auth', cache: 'none', auth: 'keyProof', body: JSON_BODY_MAX,
    doc: '注册（验证码；幂等）',
    handler: async (c) => {
      await hit(c.env, `register:${c.ip}`, HOUR, LIMITS.registerPerIpHour, c.now);
      const res = await register(c.env, c.request, body(c), c.bytes, c.now);
      return json(res.account, res.created ? 201 : 200);
    },
  },
];

/** 读接口。 */
const READ_ROUTES = [
  {
    method: 'GET', path: { prefix: '/img/' }, limiter: 'read', cache: 'self', auth: 'none',
    doc: 'R2 出图（缓存键只用路径，加查询串绕不过缓存直读 R2）',
    handler: (c) => serveImage(c.env, c.params[0], `${c.url.origin}${c.url.pathname}`, c.ctx),
  },
  {
    // 分享落地页：浏览器不签名，一律按匿名观看者渲染（带了签名头也忽略），同样走边缘缓存。
    method: 'GET', path: PAGE_PATH_RE, limiter: 'read', cache: 'edge',
    auth: 'none', doc: '只读网页（排行 / 用量 / 用户 / 作品）', handler: (c) => renderPage(c.env, c.url, c.now),
  },
  // 本人接口：钥匙不存在就 401 unknown_account，客户端据此退出本机登录。
  { method: 'GET', path: '/v1/me', ...selfRead, doc: '自己的账户', handler: async (c) => json(await selfView(c.account)) },
  { method: 'GET', path: '/v1/friends', ...selfRead, doc: '好友 / 收到 / 发出的申请', handler: async (c) => json(await listFriends(c.env, c.account)) },
  { method: 'GET', path: '/v1/blocks', ...selfRead, doc: '屏蔽列表', handler: async (c) => json(await listBlocks(c.env, c.account)) },
  { method: 'GET', path: '/v1/me/devices', ...selfRead, doc: '本账户已登录的设备', handler: async (c) => json(await listDevices(c.env, c.account)) },
  // 公开读：钥匙已失效（设备被解绑 / 账户在别处删除）按匿名处理，别让榜单整个读不了。
  {
    method: 'GET', path: '/v1/rank', ...publicRead, doc: '排行榜',
    handler: async (c) => json(await leaderboard(c.env, c.url, c.account, c.now)),
  },
  {
    method: 'GET', path: '/v1/works/popular', ...publicRead, doc: '热门作品',
    handler: async (c) => json(await popularWorks(c.env, c.url, c.now)),
  },
  {
    method: 'GET', path: new RegExp(`^/v1/works/${ID}$`), ...publicRead, doc: '作品页',
    handler: async (c) => json(await workPage(c.env, c.params[0], c.url, c.account)),
  },
  {
    method: 'GET', path: new RegExp(`^/v1/users/${ID}$`), ...publicRead, doc: '用户卡片',
    handler: async (c) => json(await userCard(c.env, c.params[0], c.account, c.now)),
  },
  {
    method: 'GET', path: new RegExp(`^/v1/users/${ID}/shelf$`), ...publicRead, doc: '用户书架',
    handler: async (c) => json(await userShelf(c.env, c.params[0], c.url, c.account)),
  },
  { method: 'GET', path: { prefix: '/' }, ...publicRead, doc: '其余读路径', handler: notFound },
];

/** 写接口：一律签名 + 防重放；先按设备钥匙过 ACCOUNT_LIMITER，再碰 D1。 */
const WRITE_ROUTES = [
  {
    method: 'DELETE', path: new RegExp(`^/v1/me/devices/${ID}$`), ...write(JSON_BODY_MAX), doc: '解绑另一台设备',
    handler: async (c) => {
      await hit(c.env, `social:${c.account.id}`, HOUR, LIMITS.socialWritePerHour, c.now);
      await removeDevice(c.env, c.account, c.params[0]);
      return noContent();
    },
  },
  {
    method: 'POST', path: '/v1/me/devices', ...write(JSON_BODY_MAX), doc: '代已互联配对的新设备绑定钥匙',
    handler: async (c) => {
      await hit(c.env, `link:${c.account.id}`, HOUR, LIMITS.deviceLinkPerHour, c.now);
      await spend(c.env, 'write_rows', SMALL_WRITE_ROWS, c.now);
      const res = await addDevice(c.env, c.account, body(c), c.now);
      return json(res.account, res.created ? 201 : 200);
    },
  },
  {
    method: 'POST', path: '/v1/shelf', ...write(MAX_SHELF_BODY), doc: '增量上报书架',
    handler: async (c) => {
      await hit(c.env, `shelf:${c.account.id}`, HOUR, LIMITS.shelfUploadPerHour, c.now);
      const upload = normalizeUpload(body(c), c.now);
      const res = await applyShelfDelta(c.env, c.account, c.account.keyId, upload, c.now);
      await deleteMedia(c.env, res.coverKeys);
      // 已提交清理批，但尚未接收新书架。旧客户端也不可把空 works 当作上传成功。
      if (res.resetProgress) return json({ error: 'reset_progress', remaining: res.shelfCount }, 409);
      return json({ works: res.works, shelfCount: res.shelfCount });
    },
  },
  {
    method: ['PUT', 'DELETE'], path: '/v1/me/avatar', ...write(AVATAR_MAX_BYTES), doc: '上传 / 清除头像',
    handler: async (c) => {
      await hit(c.env, `media:${c.account.id}`, HOUR, LIMITS.mediaUploadPerHour, c.now);
      if (c.request.method === 'DELETE') {
        await clearAvatar(c.env, c.account);
        return json({ avatar: null });
      }
      return json({ avatar: `/img/${await setAvatar(c.env, c.account, c.bytes, c.now)}` });
    },
  },
  {
    method: 'PUT', path: new RegExp(`^/v1/works/${ID}/cover$`), ...write(COVER_MAX_BYTES), doc: '提交封面缩略图（投票）',
    handler: async (c) => {
      await hit(c.env, `media:${c.account.id}`, HOUR, LIMITS.mediaUploadPerHour, c.now);
      await spend(c.env, 'write_rows', COVER_VOTE_WRITE_ROWS, c.now);
      // h 在查询串里：查询串计入签名（auth.js signingString），中途改不了。
      return json(await setWorkCover(c.env, c.account, c.params[0], c.bytes, c.now, c.url.searchParams.get('h')));
    },
  },
  {
    method: 'POST', path: new RegExp(`^/v1/works/${ID}/cover/vote$`), ...write(JSON_BODY_MAX), doc: '不带字节的封面投票 / 确认',
    handler: async (c) => {
      await hit(c.env, `cover:${c.account.id}`, HOUR, LIMITS.coverVotePerHour, c.now);
      const b = body(c);
      // check 只读不写票（确认票流程的第一步，每部作品一次），只计防重放 / 限流那几行。
      const checkOnly = b !== null && typeof b === 'object' && b.check === true;
      await spend(c.env, 'write_rows', checkOnly ? COVER_CHECK_WRITE_ROWS : COVER_VOTE_WRITE_ROWS, c.now);
      return json(await voteWorkCover(c.env, c.account, c.params[0], b, c.now));
    },
  },
  {
    method: 'POST', path: new RegExp(`^/v1/friends/${ID}$`), ...write(JSON_BODY_MAX), doc: '申请或接受好友',
    handler: socialWrite(async (c) => json(await addFriend(c.env, c.account, c.params[0], c.now))),
  },
  {
    method: 'DELETE', path: new RegExp(`^/v1/friends/${ID}$`), ...write(JSON_BODY_MAX), doc: '删好友 / 撤回 / 拒绝',
    handler: socialWrite(async (c) => (await removeFriend(c.env, c.account, c.params[0]), noContent())),
  },
  {
    method: 'POST', path: new RegExp(`^/v1/blocks/${ID}$`), ...write(JSON_BODY_MAX), doc: '屏蔽（同时删好友关系）',
    handler: socialWrite(async (c) => (await blockAccount(c.env, c.account, c.params[0], c.now), noContent())),
  },
  {
    method: 'DELETE', path: new RegExp(`^/v1/blocks/${ID}$`), ...write(JSON_BODY_MAX), doc: '取消屏蔽',
    handler: socialWrite(async (c) => (await unblockAccount(c.env, c.account, c.params[0]), noContent())),
  },
  {
    method: 'POST', path: '/v1/reports', ...write(JSON_BODY_MAX), doc: '举报',
    handler: socialWrite(async (c) => json(await fileReport(c.env, c.account, body(c), c.now), 201)),
  },
  {
    method: 'PATCH', path: '/v1/me', ...write(JSON_BODY_MAX), doc: '改昵称 / 可见性',
    handler: socialWrite(async (c) => json(await updateProfile(c.env, c.account, body(c)))),
  },
  {
    method: 'DELETE', path: '/v1/me', ...write(JSON_BODY_MAX), doc: '删除账户与全部数据',
    handler: async (c) => {
      await deleteAccount(c.env, c.account);
      return noContent();
    },
  },
  {
    method: ANY, path: { prefix: '/' }, limiter: 'account', cache: 'none', auth: 'none', doc: '其余写路径',
    handler: notFound,
  },
];

/** 全部路由，按优先级排好。 */
export const ROUTES = checkRouteCredentials(Object.freeze([
  ...HEAD_ROUTES,
  ...DECISIONS_API_ROUTES,
  ...SRS_DONATION_ROUTES,
  ...FEEDBACK_API_ROUTES,
  ...FEEDBACK_ROUTES,
  ...DEV_CONSOLE_ROUTES,
  ...ACCOUNT_ENTRY_ROUTES,
  ...READ_ROUTES,
  ...WRITE_ROUTES,
]));

/**
 * 分发器执行的凭据（credentials.js 里 enforcedBy: 'dispatcher' 的每一种都必须在这里有实现）。
 * 返回账户（或 null = 匿名）；返回 Response 时分发器直接回它（处理台未登录时的登录页 / 跳转）。
 * @type {Readonly<Record<string, (c: import('./router.js').RouteContext) => Promise<any> | any>>}
 */
export const AUTH_RESOLVERS = Object.freeze({
  signature: (c) => c.auth(c.bytes || new Uint8Array(), { mutating: c.request.method !== 'GET' }),
  developerSignature: (c) => c.auth(c.bytes || new Uint8Array(), { mutating: c.request.method !== 'GET' }),
  signatureOptional: (c) => c.auth(new Uint8Array(), { optional: true, unknownAsAnonymous: true }),
  signatureIfPresent: (c) => (c.request.headers.get('X-Fushi-Account') ? c.auth(c.bytes || new Uint8Array(), { mutating: true }) : null),
  ciToken: (c) => (requireEnvToken(c.request, c.env, 'ciToken'), null),
  usageToken: (c) => (requireEnvToken(c.request, c.env, 'usageToken'), null),
  decisionKey: (c) => decisionKeyAccount(c.env, c.request, c.now),
  feedbackKey: (c) => feedbackKeyAccount(c.env, c.request, c.now),
  basicAdmin: (c) => (checkBasicAuth(c.request, c.env), null),
  devSession: devSessionAuth,
});
