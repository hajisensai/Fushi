// 凭据类型登记表：路由表（routes.js）每条路由的 auth 字段只能取这里的键。
//
// 每种凭据写明由谁执行（dispatcher = worker.js 分发器在调处理函数之前验；handler = 凭据绑在资源上
// ——回执 / 捐赠者 / 分享链接 token——只能由处理函数拿到资源后验）和失败时回什么。失败的状态码与
// 错误码是 wire 契约：客户端与 CI 脚本按它们分支（CI / 用量上传没配 token 时 404「接口不存在」，
// 个人密钥一律 401 坏码防探测……），这里登记、test/routes.test.js 逐条核对，改一处就红。
//
// Bearer 的解析只有 bearerToken 一份；环境变量里的共享密钥只有 requireEnvToken 一份。

import { HttpError, timingSafeEqual } from './util.js';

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
 * }} Credential
 * signsBody：签名覆盖请求体，分发器先读体再验；其余凭据先验再读体（凭据不对就不读体）。
 */

/** @type {Readonly<Record<string, Credential>>} */
export const CREDENTIALS = Object.freeze({
  none: { enforcedBy: 'none', failures: [], doc: '无需凭据' },
  signature: {
    enforcedBy: 'dispatcher',
    failures: [[401, 'auth_required'], [401, 'unknown_account'], [401, 'bad_time'], [401, 'stale_time'],
      [401, 'bad_signature'], [401, 'replayed']],
    doc: '设备钥匙签名（auth.js）；写请求防重放',
    signsBody: true,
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
    failures: [[401, 'dev_session_required'], [403, 'bad_origin']],
    doc: '处理台会话 Cookie（devconsole.js）；没有会话时 GET /dev 给登录页、其余 GET 跳回 /dev、JSON 与 POST 401',
  },
  linkToken: {
    enforcedBy: 'handler',
    failures: [[404, 'not_found']],
    doc: '链接里的 token 即凭据（拍板台附件分享 / SRS 捐赠 feed），撤销后 404',
  },
});
