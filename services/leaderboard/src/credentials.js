// 凭据类型登记表：路由表（routes.js）每条路由的 auth 字段只能取这里的键。
//
// 每种凭据写明由谁执行（dispatcher = worker.js 分发器在调处理函数之前验；handler = 凭据绑在资源上
// ——回执 / 捐赠者 / 分享链接 token——只能由处理函数拿到资源后验）和失败时回什么。失败的状态码与
// 错误码是 wire 契约：客户端与 CI 脚本按它们分支（CI / 用量上传没配 token 时 404「接口不存在」，
// 个人密钥一律 401 坏码防探测……）。这里登记；test/routes.test.js 对每种分发器执行的凭据各发几个
// 失败请求，断言回的 (状态码, 错误码) 都在登记的 failures 里——实际行为改了而登记没跟上就红。
//
// requiresRoles：这种凭据只证明「是某个账户」，能走哪些路由由路由的 roles 决定（开发者 / 协查）。
// 默认拒绝：用它的路由必须声明非空 roles，checkRouteCredentials 在 Worker 加载路由表时就抛错，
// 分发器也按凭据（不是按路由有没有写 roles）决定是否验角色——漏写 roles 起不来，而不是放行。
//
// Bearer 的解析只有 bearerToken 一份；环境变量里的共享密钥只有 requireEnvToken 一份。

import { HttpError, timingSafeEqual } from './util.js';
import { findRoute } from './router.js';

/**
 * `Authorization: Bearer <token>` 里的 token（scheme 大小写不敏感）；没有 / 形状不对为 ''。
 * @param {Request} request
 * @returns {string}
 */
export function bearerToken(request) {
  const m = /^Bearer\s+(\S+)\s*$/i.exec(request.headers.get('Authorization') || '');
  return m ? m[1] : '';
}

/** 环境变量里的共享 Bearer 密钥：没配 → 整组接口当不存在（404）；token 不对 → 401。 */
const ENV_TOKENS = Object.freeze({
  ciToken: 'FEEDBACK_CI_TOKEN',
  usageToken: 'USAGE_UPLOAD_TOKEN',
});

/**
 * @param {Request} request
 * @param {Record<string, unknown>} env
 * @param {keyof typeof ENV_TOKENS} kind
 */
export function requireEnvToken(request, env, kind) {
  const name = ENV_TOKENS[kind];
  const token = typeof env[name] === 'string' ? env[name] : '';
  if (!token) throw new HttpError(404, 'not_found');
  const given = bearerToken(request);
  if (!given || !timingSafeEqual(given, token)) throw new HttpError(401, 'unauthorized');
}

/**
 * @typedef {{
 *   enforcedBy: 'none' | 'dispatcher' | 'handler',
 *   failures: ReadonlyArray<readonly [number, string]>,
 *   doc: string,
 *   signsBody?: boolean,
 *   requiresRoles?: boolean,
 * }} Credential
 * signsBody：签名覆盖请求体，分发器先读体再验；其余凭据先验再读体（凭据不对就不读体）。
 * requiresRoles：路由必须声明非空 roles，分发器按它验角色（见文件头「默认拒绝」）。
 */

/** 签名凭据共有的失败语义。 */
const SIGNATURE_FAILURES = Object.freeze([[401, 'auth_required'], [401, 'unknown_account'], [401, 'bad_time'],
  [401, 'stale_time'], [401, 'bad_signature'], [401, 'replayed']]);

/** @type {Readonly<Record<string, Credential>>} */
export const CREDENTIALS = Object.freeze({
  none: { enforcedBy: 'none', failures: [], doc: '无需凭据' },
  signature: {
    enforcedBy: 'dispatcher',
    failures: SIGNATURE_FAILURES,
    doc: '设备钥匙签名（auth.js）；写请求防重放。只证明「是某个账户」，不能带 roles（开发者接口用 developerSignature）',
    signsBody: true,
  },
  developerSignature: {
    enforcedBy: 'dispatcher',
    failures: [...SIGNATURE_FAILURES, [403, 'not_developer']],
    doc: 'App 端开发者接口（/v1/dev/**）：设备钥匙签名 + 账户角色在路由的 roles 里',
    signsBody: true,
    requiresRoles: true,
  },
  signatureOptional: {
    enforcedBy: 'dispatcher',
    failures: [[401, 'bad_time'], [401, 'stale_time'], [401, 'bad_signature']],
    doc: '可选签名：不带按匿名；钥匙已失效也按匿名（公开读）',
  },
  signatureIfPresent: {
    enforcedBy: 'dispatcher',
    failures: [[401, 'unknown_account'], [401, 'bad_time'], [401, 'stale_time'], [401, 'bad_signature'], [401, 'replayed']],
    doc: '带了 X-Fushi-Account 就必须验过（关联账户），不带按匿名',
    signsBody: true,
  },
  keyProof: {
    enforcedBy: 'handler',
    failures: [[400, 'bad_pubkey'], [401, 'bad_signature'], [400, 'bad_code']],
    doc: '注册 / 新设备登录：body 里的公钥 + 同一把钥匙的签名 + 邮箱验证码（account.js）',
  },
  reporter: {
    enforcedBy: 'handler',
    failures: [[404, 'not_found'], [401, 'auth_required'], [401, 'bad_signature'], [401, 'replayed']],
    doc: '反馈人：X-Fushi-Ticket（本条回执）或提交时所用账户的签名（feedback.js feedbackForReporter）；对不上一律 404',
  },
  ticket: {
    enforcedBy: 'handler',
    failures: [[404, 'not_found']],
    doc: '只认 X-Fushi-Ticket（补传附件：签名要覆盖整个请求体，视频没法边收边验）',
  },
  ciToken: {
    enforcedBy: 'dispatcher',
    failures: [[404, 'not_found'], [401, 'unauthorized']],
    doc: 'Bearer FEEDBACK_CI_TOKEN；没配 secret 时整组 404',
  },
  usageToken: {
    enforcedBy: 'dispatcher',
    failures: [[404, 'not_found'], [401, 'unauthorized']],
    doc: 'Bearer USAGE_UPLOAD_TOKEN；没配 secret 时 404',
  },
  decisionKey: {
    enforcedBy: 'dispatcher',
    failures: [[401, 'decision_key_required'], [401, 'bad_decision_key']],
    doc: 'Bearer 拍板台密钥 fdk_…（decisions_api.js）；不存在 / 已吊销 / 账户已不是开发者一律 bad_decision_key',
  },
  feedbackKey: {
    enforcedBy: 'dispatcher',
    failures: [[401, 'feedback_key_required'], [401, 'bad_feedback_key']],
    doc: 'Bearer 反馈密钥 ffk_…（feedback_api.js）；开发者与协查都能用',
  },
  donorKey: {
    enforcedBy: 'handler',
    failures: [[401, 'bad_donor_key'], [403, 'donor_key_mismatch']],
    doc: 'Bearer donorKey（srs_donations.js）：第一次上传认领 donorId，之后必须同一把',
  },
  basicAdmin: {
    enforcedBy: 'dispatcher',
    failures: [[503, 'admin_not_configured'], [401, 'admin_auth']],
    doc: 'HTTP Basic ADMIN_USER / ADMIN_PASS（admin.js）',
  },
  devSession: {
    enforcedBy: 'dispatcher',
    failures: [[401, 'dev_session_required'], [403, 'bad_origin'], [403, 'not_developer']],
    requiresRoles: true,
    doc: '处理台会话 Cookie（devconsole.js）；没有会话时 GET /dev 给登录页、其余 GET 跳回 /dev、JSON 与 POST 401',
  },
  linkToken: {
    enforcedBy: 'handler',
    failures: [[404, 'not_found']],
    doc: '链接里的 token 即凭据（拍板台附件分享 / SRS 捐赠 feed），撤销后 404',
  },
});

/**
 * 路由表与凭据登记表的结构约束：凭据类型必须登记过；requiresRoles 的凭据必须声明非空 roles（默认
 * 拒绝）；不要求角色的凭据不许带 roles（不然分发器不验、写了等于没写）。Worker 加载路由表时调用，
 * 不满足直接抛错——漏写 roles 的路由部署不出去。
 * @param {ReadonlyArray<import('./router.js').Route>} routes
 * @returns {ReadonlyArray<import('./router.js').Route>} routes 本身
 */
export function checkRouteCredentials(routes) {
  for (const r of routes) {
    const where = `${[r.method].flat().join('|')} ${String(r.path.prefix ?? r.path)}`;
    const cred = CREDENTIALS[r.auth];
    if (!cred) throw new Error(`route ${where}: unknown auth ${r.auth}`);
    const hasRoles = Array.isArray(r.roles) && r.roles.length > 0;
    if (cred.requiresRoles && !hasRoles) throw new Error(`route ${where}: auth ${r.auth} requires non-empty roles`);
    if (!cred.requiresRoles && r.roles !== undefined) throw new Error(`route ${where}: auth ${r.auth} does not take roles`);
  }
  return routes;
}

/**
 * 某角色的会话 / 签名能不能走这条请求（只看角色，不看凭据本身是否有效）。不要求角色的凭据（公开、
 * 反馈人、个人密钥……）对任何角色都算可走；要求角色的按 roles 判，没写一律不可走。
 * @param {ReadonlyArray<import('./router.js').Route>} routes
 * @param {string} role
 * @param {string} method
 * @param {string} path
 * @returns {boolean}
 */
export function routeAllowedFor(routes, role, method, path) {
  const hit = findRoute(routes, method, path);
  if (!hit) return false;
  if (!CREDENTIALS[hit.route.auth]?.requiresRoles) return true;
  return (hit.route.roles ?? []).includes(role);
}
