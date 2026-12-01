// 账户角色与能力：全 Worker 唯一的角色判据。路由表（routes.js）的 roles 字段、处理台、反馈与拍板台
// 都按这里判，不再各写 `role === 'dev'`。
//
//   dev     开发者：处理台全部功能、回复反馈人 / 改状态、拍板台与拍板台密钥。
//   triage  反馈协查：只读反馈、写内部批改、签发 / 吊销自己的反馈密钥。
//   user    普通用户。

import { HttpError } from './util.js';

/** 账户可取的角色（accounts.role；管理接口只收这三种）。 */
export const ACCOUNT_ROLES = Object.freeze(['dev', 'triage', 'user']);

/** 能看反馈、写内部批注的角色。 */
export const FEEDBACK_VIEWER_ROLES = Object.freeze(['dev', 'triage']);

/** 只有开发者的能力（对外回复、改状态、拍板台……）。 */
export const DEVELOPER_ROLES = Object.freeze(['dev']);

/**
 * SQL 片段 `('dev')`：查询里「是开发者」的判据（`<列> IN ${DEVELOPER_ROLES_SQL}`）。角色是本文件的常量、
 * 不来自输入，可以内联。
 */
export const DEVELOPER_ROLES_SQL = `(${DEVELOPER_ROLES.map((r) => `'${r}'`).join(', ')})`;

/**
 * @param {string | null | undefined} role
 * @returns {boolean}
 */
export function isDeveloper(role) {
  return DEVELOPER_ROLES.includes(role);
}

/**
 * @param {string | null | undefined} role
 * @returns {boolean}
 */
export function canViewFeedback(role) {
  return FEEDBACK_VIEWER_ROLES.includes(role);
}

/**
 * 账户角色不在 roles 里 → 403 not_developer（对外只有这一个错误码，客户端据它提示「不是开发者账户」）。
 * @param {{role?: string} | null | undefined} account
 * @param {readonly string[]} roles
 * @returns {any} account
 */
export function requireRoles(account, roles) {
  if (!account || !roles.includes(account.role)) throw new HttpError(403, 'not_developer');
  return account;
}
