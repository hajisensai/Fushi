// 拍板台（迁移 0020）：AI 代理写入待拍事项，开发者在处理台 /dev/decisions 拍板，代理按结果执行后结单。
//
//   GET  /dev/decisions?stage=todo|explain|exec|wait|later|never|closed|all   列表（默认 todo = 待拍）
//   GET  /dev/decisions.json?sig=…   客户端同步：签名没变回 {same:true}，变了回全部卡片 HTML
//   GET  /dev/decisions.js           客户端脚本（decisions_client.js）
//   POST /dev/d/:id   {v, text, back}   拍板并 / 或留言：v ∈ VERDICTS | choice:<key> | clear | note
//                                     Accept: application/json → 回这一条的新卡片（不跳转）；否则 303 回原栏
//
// 写入事项、补解释、结单走本机 CLI scripts/decisions.mjs（wrangler 直连 D1，与 feedback.mjs 同一套凭据），
// 网页只给开发者拍板和留言。SQL 与校验都在这里，CLI 与 Worker 共用一份。
//
// 七个决定（docs/agent/decision-board.md 写了代理拿到各个决定后怎么做）：
//   do 做（有 choices 时换成 choice:<key>） / skip 不做 / later 以后 / never 永远不做（进功能黑名单）
//   explain 没看懂（代理留 claude 留言解释，之后回到待拍） / mockup 要设计图（代理画 html 设计图附上来并留言，之后回到待拍）
//   / delegate 你定（代理按自己的判断做）
//
// 等待中（迁移 0033）：待执行的事项卡在别人身上时，代理用 CLI `block` 记下等谁（blocked_on）——
// 追问维护者（`--ask` 自动建一条待拍子事项）、等另一条已有事项（`--on`）、等外部（`--external`）。
// stage 推导成 wait，不在代理的默认动作列表里；子事项结单 / 撤回时同一批 SQL 里自动解除父项并留言，父项回到待执行。

import { HttpError, b64urlEncode } from './util.js';
import { DEVELOPER_ROLES_SQL } from './roles.js';
import { esc } from './pages.js';
import { lightboxImage } from './lightbox.js';

export const DECISION_KINDS = { pr: 'PR', feedback: '反馈', issue: 'Issue', review: '审查', design: '设计', other: '其他' };
export const DECISION_RECS = { do: '建议做', skip: '建议不做', never: '建议永远不做', later: '建议以后', weigh: '看取舍' };
export const DECISION_VERDICTS = {
  do: '做', choice: '选', skip: '不做', later: '以后', never: '永远不做', explain: '没看懂', mockup: '要设计图', delegate: '你定',
};
export const DECISION_STATES = ['open', 'done', 'dropped'];
export const DECISION_STAGES = [
  ['todo', '待拍'], ['explain', '等解释'], ['exec', '待执行'], ['wait', '等待中'], ['later', '以后'], ['never', '永远不做'], ['closed', '已结'], ['all', '全部'],
];
export const DECISION_LIMITS = {
  idMax: 40, titleMax: 200, askMax: 6000, prosConsMax: 2000, sourceMax: 500, originalMax: 8000, noteMax: 4000, resolutionMax: 4000,
  choicesMax: 6, choiceLabelMax: 60, listMax: 500, fileMax: 10 * 1024 * 1024, filesMax: 10, fileNameMax: 120, blockWhoMax: 200,
};
export const DECISION_ID_RE = /^[A-Za-z0-9_-]{1,40}$/;
const CHOICE_KEY_RE = /^[a-z0-9]{1,8}$/;

/** 去掉控制字符（保留换行 / 制表），去首尾空白。 */
function clean(v, max, field, { required = false } = {}) {
  if (v === undefined || v === null || v === '') {
    if (required) throw new Error(`${field} 不能为空`);
    return null;
  }
  if (typeof v !== 'string') throw new Error(`${field} 必须是字符串`);
  // eslint-disable-next-line no-control-regex
  const s = v.replace(/\r\n?/g, '\n').replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, '').trim();
  if (!s) {
    if (required) throw new Error(`${field} 不能为空`);
    return null;
  }
  if (s.length > max) throw new Error(`${field} 超过 ${max} 字`);
  return s;
}

/**
 * 写入方（CLI）给的一条事项 → 规范化后的行。不合法直接抛错（整批不写）。
 * @param {Record<string, unknown>} input
 * @returns {{id: string, kind: string, title: string, ask: string, pros: string|null, cons: string|null,
 *   choices: string|null, source: string|null, original: string|null, rec: string}}
 */
export function normalizeDecision(input) {
  if (!input || typeof input !== 'object') throw new Error('事项必须是对象');
  const id = typeof input.id === 'string' ? input.id.trim() : '';
  if (!DECISION_ID_RE.test(id)) throw new Error(`id 不合法：${input.id}（只允许字母数字 _ -，最长 40）`);
  const kind = input.kind ?? 'other';
  if (!(kind in DECISION_KINDS)) throw new Error(`${id}: kind 不合法：${kind}`);
  const rec = input.rec ?? 'weigh';
  if (!(rec in DECISION_RECS)) throw new Error(`${id}: rec 不合法：${rec}`);
  let choices = null;
  // 导出的行（list --raw / show）里 choices 是库里存的 JSON 文本，回灌时按同一份文本解析。
  let rawChoices = input.choices;
  if (typeof rawChoices === 'string') {
    try {
      rawChoices = JSON.parse(rawChoices);
    } catch {
      throw new Error(`${id}: choices 不是合法 JSON`);
    }
  }
  if (rawChoices !== undefined && rawChoices !== null) {
    if (!Array.isArray(rawChoices) || rawChoices.length < 2 || rawChoices.length > DECISION_LIMITS.choicesMax) {
      throw new Error(`${id}: choices 要 2–${DECISION_LIMITS.choicesMax} 项`);
    }
    const seen = new Set();
    const list = rawChoices.map((c) => {
      const key = c && typeof c.key === 'string' ? c.key.trim() : '';
      if (!CHOICE_KEY_RE.test(key) || seen.has(key)) throw new Error(`${id}: choice key 不合法或重复：${c && c.key}`);
      seen.add(key);
      return { key, label: clean(c.label ?? key, DECISION_LIMITS.choiceLabelMax, `${id}: choice label`, { required: true }) };
    });
    choices = JSON.stringify(list);
  }
  return {
    id,
    kind,
    title: clean(input.title, DECISION_LIMITS.titleMax, `${id}: title`, { required: true }),
    ask: clean(input.ask, DECISION_LIMITS.askMax, `${id}: ask`, { required: true }),
    pros: clean(input.pros, DECISION_LIMITS.prosConsMax, `${id}: pros`),
    cons: clean(input.cons, DECISION_LIMITS.prosConsMax, `${id}: cons`),
    choices,
    source: clean(input.source, DECISION_LIMITS.sourceMax, `${id}: source`),
    original: clean(input.original, DECISION_LIMITS.originalMax, `${id}: original`),
    rec,
  };
}

/**
 * 写入方给的一条事项里的迁移字段（verdict / choice / verdictAt / notes）。`list --raw` / `show` 导出的行
 * 自带 `verdict: null`、`notes: []`，原样回灌 `add` 是常见用法：null / 空数组一律等于「没给」，
 * 不能当成非法决定把整批卡死；导出行的列名 `verdict_at` / 留言的 `created_at` 与手写的 `verdictAt` / `at` 等价。
 * @param {Record<string, unknown>} input
 * @returns {{verdict: string|null, choice: string|null, verdictAt: number|null,
 *   notes: Array<{author: unknown, body: unknown, at: number|null}>}}
 */
export function decisionMigrationFields(input) {
  const raw = input && typeof input === 'object' ? input : {};
  const safeInt = (v) => (Number.isSafeInteger(v) ? v : null);
  const verdict = raw.verdict === undefined || raw.verdict === null ? null : String(raw.verdict);
  const choice = raw.choice === undefined || raw.choice === null ? null : String(raw.choice);
  const verdictAt = safeInt(raw.verdictAt) ?? safeInt(raw.verdict_at);
  if (raw.notes !== undefined && raw.notes !== null && !Array.isArray(raw.notes)) {
    throw new Error(`${raw.id}: notes 必须是数组`);
  }
  const notes = (Array.isArray(raw.notes) ? raw.notes : []).map((n) => {
    const note = n && typeof n === 'object' ? n : {};
    return { author: note.author, body: note.body, at: safeInt(note.at) ?? safeInt(note.created_at) };
  });
  return { verdict, choice, verdictAt, notes };
}

// ---- 附件（迁移 0023） ----

/**
 * 能附的文件：扩展名 → [回包 Content-Type, 卡片里的展示方式]。md / txt 按纯文本回（浏览器直接看，不会触发下载）。
 * 只认这张表，其余扩展名 CLI 拒收。
 */
export const DECISION_FILE_TYPES = Object.freeze({
  html: ['text/html; charset=utf-8', 'html'], htm: ['text/html; charset=utf-8', 'html'],
  md: ['text/plain; charset=utf-8', 'text'], markdown: ['text/plain; charset=utf-8', 'text'], txt: ['text/plain; charset=utf-8', 'text'],
  png: ['image/png', 'image'], jpg: ['image/jpeg', 'image'], jpeg: ['image/jpeg', 'image'], webp: ['image/webp', 'image'],
  gif: ['image/gif', 'image'], svg: ['image/svg+xml', 'image'],
});

/**
 * 文件名 → {ext, type, view}；扩展名不在表里返回 null。
 * @param {string} name
 * @returns {{ext: string, type: string, view: 'html'|'text'|'image'}|null}
 */
export function decisionFileType(name) {
  const m = /\.([A-Za-z0-9]+)$/.exec(String(name || ''));
  const t = m && DECISION_FILE_TYPES[m[1].toLowerCase()];
  return t ? { ext: m[1].toLowerCase(), type: t[0], view: t[1] } : null;
}

/**
 * files 列 → 合法条目（坏 JSON / 坏条目丢掉，key 必须落在本事项的 decisions/<id>/ 下）。
 * @param {string|null} raw
 * @param {string} id
 * @returns {Array<{name: string, type: string, key: string, bytes: number}>}
 */
export function parseDecisionFiles(raw, id) {
  let list;
  try {
    list = JSON.parse(raw || '[]');
  } catch {
    return [];
  }
  if (!Array.isArray(list)) return [];
  return list.filter((f) => f && typeof f.name === 'string' && typeof f.key === 'string'
    && f.key.startsWith(`decisions/${id}/`) && decisionFileType(f.name));
}

export const SET_FILES_SQL = `UPDATE decisions SET files = ?2, updated_at = ?3 WHERE id = ?1`;

/** 网页上传：原子追加一个附件（json_insert 到数组末尾），并刷新 updated_at 让别的页面同步到。 */
const APPEND_FILE_SQL = `UPDATE decisions SET files = json_insert(COALESCE(files, '[]'), '$[#]', json(?2)), updated_at = ?3
  WHERE id = ?1 AND state = 'open'`;

/** 网页上传一次请求的体积上限（整包进 Worker 内存）：最多约 3 个满额文件；页面脚本一次只传一个文件。 */
export const DECISION_UPLOAD_BODY_MAX = 3 * DECISION_LIMITS.fileMax + 64 * 1024;

/**
 * 开发者在拍板台网页上传附件（POST /dev/d/:id/files，multipart 字段 file 可多个）。
 * 校验扩展名 / 大小 / 总数后写 R2（decisions/<id>/<随机>-<安全名>），逐个原子追加进 files 列，
 * 再以开发者身份留一条「上传了附件：…」，代理巡检时能看到。
 * @param {object} env
 * @param {{id: string}} dev
 * @param {string} id
 * @param {File[]} files
 * @param {number} now
 * @returns {Promise<string[]>} 收下的文件名
 */
export async function uploadDecisionFiles(env, dev, id, files, now) {
  if (!DECISION_ID_RE.test(id)) throw new HttpError(404, 'not_found');
  const row = await env.DB.prepare('SELECT state, files FROM decisions WHERE id = ?1').bind(id).first();
  if (!row) throw new HttpError(404, 'not_found');
  if (row.state !== 'open') throw new HttpError(409, 'decision_closed');
  const list = files.filter((f) => f && typeof f === 'object' && typeof f.name === 'string' && f.size > 0);
  if (!list.length) throw new HttpError(400, 'no_file');
  if (parseDecisionFiles(row.files, id).length + list.length > DECISION_LIMITS.filesMax) throw new HttpError(400, 'too_many_files');
  for (const f of list) {
    if (!decisionFileType(f.name)) throw new HttpError(400, 'bad_file_type');
    if (f.name.length > DECISION_LIMITS.fileNameMax) throw new HttpError(400, 'bad_file_name');
    if (f.size > DECISION_LIMITS.fileMax) throw new HttpError(413, 'file_too_large');
  }
  const names = [];
  for (const f of list) {
    const nonce = [...crypto.getRandomValues(new Uint8Array(4))].map((b) => b.toString(16).padStart(2, '0')).join('');
    const key = `decisions/${id}/${nonce}-${f.name.replace(/[^A-Za-z0-9._-]+/g, '_')}`;
    const type = decisionFileType(f.name).type;
    await env.MEDIA.put(key, await f.arrayBuffer(), { httpMetadata: { contentType: type } });
    const entry = { name: f.name, type, key, bytes: f.size, by: 'dev' };
    await env.DB.prepare(APPEND_FILE_SQL).bind(id, JSON.stringify(entry), now).run();
    names.push(f.name);
  }
  await env.DB.prepare(ADD_NOTE_SQL).bind(id, 'dev', dev.id, `上传了附件：${names.join('、')}`, now).run();
  return names;
}

/** 文件选择框的 accept：与 DECISION_FILE_TYPES 同一张表。 */
const UPLOAD_ACCEPT = Object.keys(DECISION_FILE_TYPES).map((e) => `.${e}`).join(',');

/**
 * GET /dev/d/:id/f/:n：从 R2 取附件。回包一律 CSP sandbox（不透明源：页面脚本照跑，但读不到处理台
 * 的 Cookie / 同源接口），只许本站嵌进 iframe 预览；nosniff 防按内容猜类型。
 * @returns {Promise<Response>}
 */
export async function decisionFileResponse(env, id, n) {
  const row = await env.DB.prepare('SELECT files FROM decisions WHERE id = ?1').bind(id).first();
  const f = row && parseDecisionFiles(row.files, id)[n];
  if (!f) throw new HttpError(404, 'not_found');
  return fileResponse(env, f, { frameAncestors: "'self'", cache: 'private, max-age=300' });
}

/**
 * 附件回包（处理台与公开分享共用）：Content-Type 只按扩展名表定，一律 CSP sandbox + nosniff。
 * @param {object} env
 * @param {{name: string, key: string}} f
 * @param {{frameAncestors: string, cache: string, extra?: Record<string, string>}} opts
 * @returns {Promise<Response>}
 */
async function fileResponse(env, f, { frameAncestors, cache, extra = {} }) {
  const obj = await env.MEDIA.get(f.key);
  if (!obj) throw new HttpError(404, 'not_found');
  return new Response(obj.body, {
    headers: {
      'Content-Type': decisionFileType(f.name).type,
      'Content-Security-Policy': `sandbox allow-scripts allow-popups allow-forms allow-modals; frame-ancestors ${frameAncestors}`,
      'X-Content-Type-Options': 'nosniff',
      'Content-Disposition': `inline; filename*=UTF-8''${encodeURIComponent(f.name)}`,
      'Cache-Control': cache,
      'Referrer-Policy': 'no-referrer',
      ...extra,
    },
  });
}

// ---- 附件公开分享（迁移 0025） ----
//
// 开发者在处理台附件旁点「分享」→ 签发 token，GET /share/f/<token> 不登录可读这一个附件（只读，沿用 sandbox CSP）。
// 按 (decision_id, file_key) 定位，不按序号：删掉前面的附件不会让链接错指到别的文件。
// 失效条件（任一即 404）：撤销；附件已从事项里删掉；签发人已不是开发者。

export const DECISION_SHARE_PATH = '/share/f/';
export const DECISION_SHARE_TOKEN_RE = /^[A-Za-z0-9_-]{32}$/;

/** 同一附件已有未撤销的分享就忽略（部分唯一索引），并发点两次也只留一条。 */
const INSERT_SHARE_SQL = `INSERT OR IGNORE INTO decision_file_shares (token, decision_id, file_key, created_by, created_at)
  VALUES (?1, ?2, ?3, ?4, ?5)`;
const ACTIVE_SHARE_SQL = `SELECT token FROM decision_file_shares WHERE decision_id = ?1 AND file_key = ?2 AND revoked_at IS NULL`;
/** 「有效」分享 = 未撤销且签发人仍是开发者（与公开路由同一口径）；处理台据此显示按钮。 */
const LIVE_SHARES_SQL = `SELECT s.decision_id, s.file_key, s.token FROM decision_file_shares s
  JOIN accounts a ON a.id = s.created_by AND a.role IN ${DEVELOPER_ROLES_SQL} WHERE s.revoked_at IS NULL`;
/**
 * 签发前先撤掉该附件上签发人已不是开发者的那条：它对外已经 404，但还占着部分唯一索引，
 * 不撤的话「分享」会把这条死链接原样回给新的签发人。
 */
const REVOKE_ORPHAN_SHARE_SQL = `UPDATE decision_file_shares SET revoked_at = ?3
  WHERE decision_id = ?1 AND file_key = ?2 AND revoked_at IS NULL
    AND NOT EXISTS (SELECT 1 FROM accounts a WHERE a.id = decision_file_shares.created_by AND a.role IN ${DEVELOPER_ROLES_SQL})`;
const REVOKE_SHARE_SQL = `UPDATE decision_file_shares SET revoked_at = ?3 WHERE decision_id = ?1 AND file_key = ?2 AND revoked_at IS NULL`;
/** 分享 / 撤销也刷新 updated_at：卡片版本变了，别的开着的处理台页面会同步到按钮状态。 */
const TOUCH_DECISION_SQL = 'UPDATE decisions SET updated_at = ?2 WHERE id = ?1';

/**
 * 某事项第 n 个附件（不存在 404）。
 * @param {object} env
 * @param {string} id
 * @param {number} n
 * @returns {Promise<{name: string, key: string}>}
 */
async function decisionFileAt(env, id, n) {
  if (!DECISION_ID_RE.test(id)) throw new HttpError(404, 'not_found');
  const row = await env.DB.prepare('SELECT files FROM decisions WHERE id = ?1').bind(id).first();
  const f = row && Number.isInteger(n) ? parseDecisionFiles(row.files, id)[n] : null;
  if (!f) throw new HttpError(404, 'not_found');
  return f;
}

/**
 * 给第 n 个附件签发公开链接；已有未撤销的就回那一条（幂等）。
 * @param {object} env
 * @param {{id: string}} dev 签发人（必须是开发者，由调用方鉴权）
 * @param {string} id
 * @param {number} n
 * @param {number} now
 * @returns {Promise<{token: string, path: string, name: string, created: boolean}>}
 */
export async function shareDecisionFile(env, dev, id, n, now) {
  const f = await decisionFileAt(env, id, n);
  const token = b64urlEncode(crypto.getRandomValues(new Uint8Array(24)));
  await env.DB.prepare(REVOKE_ORPHAN_SHARE_SQL).bind(id, f.key, now).run();
  const r = await env.DB.prepare(INSERT_SHARE_SQL).bind(token, id, f.key, dev.id, now).run();
  const created = !!(r.meta && r.meta.changes === 1);
  const cur = created ? { token } : await env.DB.prepare(ACTIVE_SHARE_SQL).bind(id, f.key).first();
  if (!cur) throw new HttpError(409, 'share_conflict');
  if (created) await env.DB.prepare(TOUCH_DECISION_SQL).bind(id, now).run();
  return { token: cur.token, path: DECISION_SHARE_PATH + cur.token, name: f.name, created };
}

/**
 * 撤销第 n 个附件的公开链接（没有分享也算成功）。
 * @returns {Promise<{revoked: number, name: string}>} revoked = 撤掉的条数
 */
export async function revokeDecisionFileShare(env, id, n, now) {
  const f = await decisionFileAt(env, id, n);
  const r = await env.DB.prepare(REVOKE_SHARE_SQL).bind(id, f.key, now).run();
  const revoked = (r.meta && r.meta.changes) || 0;
  if (revoked) await env.DB.prepare(TOUCH_DECISION_SQL).bind(id, now).run();
  return { revoked, name: f.name };
}

/**
 * 公开路由 GET /share/f/<token>：不需要登录。撤销 / 附件已删 / 签发人不再是开发者 → 404（不区分原因，不泄露存在性）。
 * 回包与处理台同一套 sandbox CSP，但不许任何页面嵌（frame-ancestors 'none'）、不缓存（撤销即时生效）、不进搜索引擎。
 * @param {object} env
 * @param {string} token
 * @returns {Promise<Response>}
 */
export async function sharedFileResponse(env, token) {
  if (!DECISION_SHARE_TOKEN_RE.test(token)) throw new HttpError(404, 'not_found');
  const s = await env.DB.prepare(`SELECT s.decision_id, s.file_key, d.files FROM decision_file_shares s
      JOIN decisions d ON d.id = s.decision_id
      JOIN accounts a ON a.id = s.created_by AND a.role IN ${DEVELOPER_ROLES_SQL}
    WHERE s.token = ?1 AND s.revoked_at IS NULL`).bind(token).first();
  const f = s && parseDecisionFiles(s.files, s.decision_id).find((x) => x.key === s.file_key);
  if (!f) throw new HttpError(404, 'not_found');
  return fileResponse(env, f, { frameAncestors: "'none'", cache: 'no-store', extra: { 'X-Robots-Tag': 'noindex, nofollow' } });
}

/**
 * 这些事项里有效的分享（未撤销且签发人仍是开发者）：decision_id → (file_key → token)。
 * @param {object} env
 * @param {string|null} [id] 只取一条；省略取全部
 * @returns {Promise<Map<string, Map<string, string>>>}
 */
export async function activeDecisionShares(env, id = null) {
  const q = id
    ? env.DB.prepare(`${LIVE_SHARES_SQL} AND s.decision_id = ?1`).bind(id)
    : env.DB.prepare(LIVE_SHARES_SQL);
  const out = new Map();
  for (const r of (await q.all()).results || []) {
    if (!out.has(r.decision_id)) out.set(r.decision_id, new Map());
    out.get(r.decision_id).set(r.file_key, r.token);
  }
  return out;
}


function fmtSize(bytes) {
  const n = Number(bytes) || 0;
  return n >= 1024 * 1024 ? `${(n / 1024 / 1024).toFixed(1)} MB` : `${Math.max(1, Math.round(n / 1024))} KB`;
}

/**
 * 附件旁的分享控件：没分享 → 「分享」按钮；已分享 → 公开链接 +「复制链接」+「撤销分享」。
 * 无脚本也能用（表单 303 回原栏，链接可右键复制）；有脚本时 decisions_client.js 拦截表单只换这张卡，并把链接写进剪贴板。
 * @param {string} id
 * @param {number} n
 * @param {string|undefined} token 未撤销的分享 token
 * @param {string} back
 * @returns {string}
 */
function shareHtml(id, n, token, back) {
  const action = `/dev/d/${esc(id)}/f/${n}/${token ? 'unshare' : 'share'}`;
  const form = (label, cls) => `<form method="post" action="${action}" class="dshare"><input type="hidden" name="back" value="${
    esc(back)}"><button class="vb ${cls}">${label}</button></form>`;
  if (!token) return ` ${form('分享', 'v-share')}`;
  const link = DECISION_SHARE_PATH + esc(token);
  return ` <span class="dshared"><a href="${link}" class="dsharelink" target="_blank" rel="noopener noreferrer">公开链接</a>`
    + ` <button type="button" class="vb v-copy" data-href="${link}">复制链接</button>${form('撤销分享', 'v-unshare')}</span>`;
}

/** 附件块：图片出缩略图，html 默认展开 iframe 预览（sandbox，懒加载），md / txt 给打开链接。每个附件旁有分享控件。 */
function filesHtml(row, back) {
  const files = parseDecisionFiles(row.files, row.id);
  if (!files.length) return '';
  const shares = row.shares instanceof Map ? row.shares : new Map();
  const items = files.map((f, n) => {
    const href = `/dev/d/${esc(row.id)}/f/${n}`;
    const view = decisionFileType(f.name).view;
    const open = `<a href="${href}" target="_blank" rel="noopener">${esc(f.name)}</a> <span class="muted">${esc(fmtSize(f.bytes))}${
      f.by === 'dev' ? ' · 开发者上传' : ''}</span>${shareHtml(row.id, n, shares.get(f.key), back)}`;
    if (view === 'image') {
      return `<div class="dfile"><div class="dfhead">${open}</div>${lightboxImage({
        id: `d-${row.id}-f${n}`, src: `/dev/d/${row.id}/f/${n}`, alt: f.name, imgAttrs: 'loading="lazy"',
      })}</div>`;
    }
    if (view === 'html') {
      // 分享按钮放在 summary 外面：summary 里的表单按钮会和展开 / 收起抢点击。
      return `<div class="dfile"><div class="dfhead">${open}</div><details open><summary>预览</summary><iframe src="${href}" title="${
        esc(f.name)}" loading="lazy" sandbox="allow-scripts allow-popups allow-forms allow-modals"></iframe></details></div>`;
    }
    return `<div class="dfile"><div class="dfhead">${open}</div></div>`;
  }).join('');
  return `<div class="dfiles"><b>附件</b>${items}</div>`;
}

/** 留言 / 结单说明的清洗：空白 → null。 */
export function cleanDecisionText(text, max = DECISION_LIMITS.noteMax, field = '留言') {
  return clean(text ?? '', max, field);
}

// ---- 共用 SQL（?N 占位；CLI 用 inlineSql 内联成字面量执行同一份语句） ----

/** 新事项；同 id 已存在则什么都不改（重复写入不覆盖开发者已拍的结果）。 */
export const INSERT_DECISION_SQL = `INSERT INTO decisions
  (id, kind, title, ask, pros, cons, choices, source, rec, state, created_at, updated_at, original)
  VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, 'open', ?10, ?10, ?11)
  ON CONFLICT(id) DO NOTHING`;

export function insertDecisionArgs(d, now) {
  return [d.id, d.kind, d.title, d.ask, d.pros, d.cons, d.choices, d.source, d.rec, now, d.original ?? null];
}

export const SET_VERDICT_SQL = `UPDATE decisions SET verdict = ?2, choice = ?3, verdict_by = ?4, verdict_at = ?5, updated_at = ?6
  WHERE id = ?1 AND state = 'open'`;

/**
 * 网页拍板用的乐观锁版：只有当前决定仍是提交方看到的那个（?7，表单 v 的形式：'' / 'do' / 'choice:a' …）才写。
 * 两个开发者同时拍同一条时，后到的那次 changes = 0 → 409 verdict_conflict，不会悄悄覆盖先拍的人。
 */
export const SET_VERDICT_IF_SQL = `${SET_VERDICT_SQL}
  AND COALESCE(CASE WHEN verdict = 'choice' THEN 'choice:' || choice ELSE verdict END, '') = ?7`;

export const ADD_NOTE_SQL = `INSERT INTO decision_notes (decision_id, author, account_id, body, created_at)
  VALUES (?1, ?2, ?3, ?4, ?5)`;

export const CLOSE_DECISION_SQL = `UPDATE decisions SET state = ?2, resolution = ?3, updated_at = ?4 WHERE id = ?1`;

// ---- 等待中（迁移 0033） ----
//
// 写操作（结单、挂等待、解除等待）都先由下面的 *Plan 函数算成一串语句（DecisionStmt[]），Worker 用 DB.batch、
// CLI 的 wrangler 模式内联成同一个 SQL 文件执行——两种后端是同一份 SQL、同一个事务里的同一组语句。
// 需要先读库才能给出明确报错的（本条在不在、是不是待执行、子事项成不成环），读查询经 DecisionRead 注入；
// 写语句自身也带同样的条件，读完到写之间被别人改了也不会写坏（条件不命中 → 调用方按 check 判冲突）。

/** blocked_on 里外部等待的前缀：'external:<谁 / 哪里>'；其余值都是子事项 id。 */
export const DECISION_EXTERNAL_PREFIX = 'external:';

/**
 * @typedef {string|number|null} DecisionSqlArg
 * @typedef {[string, DecisionSqlArg[]]} DecisionStmt 一条 SQL + 参数（?N 占位）
 * @typedef {(sql: string, args: DecisionSqlArg[]) => Promise<Array<Record<string, any>>>} DecisionRead 只读查询，两种后端各给一个实现
 * @typedef {{on: unknown}|{external: unknown}|{ask: {title?: unknown, choices?: unknown}}} DecisionBlockTarget
 *   on = 等一条已有事项；external = 等外部（谁 / 哪里）；ask = 追问维护者（新建待拍子事项并等它）
 * @typedef {{plan: DecisionStmt[], check: number, expect: string|null}} DecisionWritePlan
 *   check = plan 里那条必须恰好改到 1 行的语句下标（不命中 = 读完之后被别人抢先改了）；
 *   expect = 执行后本条 blocked_on 应有的值（CLI 的 wrangler 模式拿不到 changes，执行完回读核对）
 */

/**
 * blocked_on → 结构化。
 * @param {{blocked_on?: string|null}} row
 * @returns {{kind: 'child', id: string}|{kind: 'external', who: string}|null}
 */
export function decisionBlock(row) {
  const b = row && row.blocked_on;
  if (!b) return null;
  return b.startsWith(DECISION_EXTERNAL_PREFIX)
    ? { kind: 'external', who: b.slice(DECISION_EXTERNAL_PREFIX.length) }
    : { kind: 'child', id: b };
}

/**
 * blocking 列（json_group_array 文本：仍在等这条的未结父项）→ [{id, title}]；坏数据当没有。
 * @param {unknown} raw
 * @returns {Array<{id: string, title: string}>}
 */
export function parseBlocking(raw) {
  let list = raw;
  if (typeof raw === 'string') {
    try {
      list = JSON.parse(raw);
    } catch {
      return [];
    }
  }
  if (!Array.isArray(list)) return [];
  return list.filter((p) => p && typeof p.id === 'string' && typeof p.title === 'string');
}

/** 从 ?2（要等的事项）顺着 blocked_on 往上走，走到 ?1（本条）就成环。最多 50 层。 */
const BLOCK_CHAIN_SQL = `WITH RECURSIVE up(x, n) AS (SELECT ?2, 0 UNION SELECT c.blocked_on, up.n + 1 FROM decisions c JOIN up ON c.id = up.x
    WHERE c.blocked_on IS NOT NULL AND up.n < 50)
  SELECT 1 AS hit FROM up WHERE x = ?1 LIMIT 1`;

/** 挂等待：只挂在未结、没在等的事项上。?2 = blocked_on，?3 = now，?4 = 说明。 */
const BLOCK_EXTERNAL_SQL = `UPDATE decisions SET blocked_on = ?2, blocked_at = ?3, blocked_note = ?4, updated_at = ?3
  WHERE id = ?1 AND state = 'open' AND blocked_on IS NULL`;

/** 等另一条事项：它必须存在且未结、不是自己、不成环。 */
const BLOCK_ON_SQL = `${BLOCK_EXTERNAL_SQL} AND ?2 <> ?1
  AND EXISTS (SELECT 1 FROM decisions c WHERE c.id = ?2 AND c.state = 'open')
  AND NOT EXISTS (${BLOCK_CHAIN_SQL})`;

/** 时间线留言：只在本批真的挂上了（blocked_on = ?5 且 blocked_at = ?4）才记。 */
const BLOCK_NOTE_SQL = `INSERT INTO decision_notes (decision_id, author, account_id, body, created_at)
  SELECT ?1, 'claude', ?2, ?3, ?4 WHERE EXISTS (SELECT 1 FROM decisions WHERE id = ?1 AND blocked_on = ?5 AND blocked_at = ?4)`;

/** 追问子事项：父项仍未结且没在等时才建（同 id 已存在直接报错、整批回滚，不会挂到别人的事项上）。?12 = 父项 id。 */
const INSERT_ASK_SQL = `INSERT INTO decisions
  (id, kind, title, ask, pros, cons, choices, source, rec, state, created_at, updated_at, original)
  SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, 'open', ?10, ?10, ?11
  WHERE EXISTS (SELECT 1 FROM decisions p WHERE p.id = ?12 AND p.state = 'open' AND p.blocked_on IS NULL)`;

/** 解除等待的留言（先于解除执行；只在仍等着 ?5 时记）。 */
const UNBLOCK_NOTE_SQL = `INSERT INTO decision_notes (decision_id, author, account_id, body, created_at)
  SELECT ?1, 'claude', ?2, ?3, ?4 WHERE EXISTS (SELECT 1 FROM decisions WHERE id = ?1 AND blocked_on = ?5)`;

/** 手动解除：仍等着读到的那个目标（?2）才清。 */
const UNBLOCK_SQL = `UPDATE decisions SET blocked_on = NULL, blocked_at = NULL, blocked_note = NULL, updated_at = ?3
  WHERE id = ?1 AND blocked_on = ?2`;

/** 子事项结单：给每个还在等它的未结父项记一条 Claude 留言（先于解除执行）。 */
const CHILD_CLOSED_NOTE_SQL = `INSERT INTO decision_notes (decision_id, author, account_id, body, created_at)
  SELECT p.id, 'claude', ?2, ?3, ?4 FROM decisions p WHERE p.blocked_on = ?1 AND p.state = 'open'`;

/** 子事项结单：解除所有等它的未结父项，父项回到待执行。 */
const RELEASE_PARENTS_SQL = `UPDATE decisions SET blocked_on = NULL, blocked_at = NULL, blocked_note = NULL, updated_at = ?2
  WHERE blocked_on = ?1 AND state = 'open'`;

/** 本条结单前刷新它所等的那条：那张卡上的「阻塞着」要跟着消失（卡片版本靠 updated_at）。 */
const TOUCH_BLOCKER_SQL = `UPDATE decisions SET updated_at = ?2 WHERE id = (SELECT blocked_on FROM decisions WHERE id = ?1)`;

/** 判断能不能挂等待要看的列（stage 推导要 claude_at）。 */
const BLOCK_ROW_SQL = `SELECT d.id, d.kind, d.state, d.verdict, d.verdict_at, d.blocked_on,
    (SELECT MAX(n.created_at) FROM decision_notes n WHERE n.decision_id = d.id AND n.author = 'claude') AS claude_at
  FROM decisions d WHERE d.id = ?1`;

/** 追问子事项 id 一次试这么多个序号。 */
const ASK_SEQ_TRY = 20;

/**
 * 追问子事项的 id：`<父 id>-ask<n>`；超过 40 字时截短父 id 前缀。
 * （不用 `~`：id 字符集 [A-Za-z0-9_-] 是路由、DOM id 与 CLI 共用的契约。）
 * @param {string} id
 * @param {number} n
 * @returns {string}
 */
export function askChildId(id, n) {
  const suffix = `-ask${n}`;
  return id.slice(0, DECISION_LIMITS.idMax - suffix.length) + suffix;
}

/** 校验里抛的普通 Error → 400 invalid（带原因）。 */
function invalidInput(fn) {
  try {
    return fn();
  } catch (e) {
    if (e instanceof HttpError) throw e;
    throw new HttpError(400, 'invalid', e.message);
  }
}

/**
 * 子事项结单时给父项的留言。
 * @param {string} childId
 * @param {'done'|'dropped'} state
 * @param {string} resolution
 * @returns {string}
 */
export function childClosedNote(childId, state, resolution) {
  const head = `子事项 #${childId} 已${state === 'dropped' ? '撤回' : '结'}：`;
  const tail = '。回到待执行';
  const room = DECISION_LIMITS.noteMax - head.length - tail.length;
  const body = resolution.length > room ? `${resolution.slice(0, room - 1)}…` : resolution;
  return head + body + tail;
}

/**
 * 结单 / 撤回（API、CLI 两种后端唯一的结单路径）：同一批里先给等着本条的父项记留言、解除它们的等待，
 * 刷新本条所等的那条，再结单。
 * @param {string} id
 * @param {unknown} state 'done' | 'dropped'
 * @param {unknown} text 处理结果
 * @param {number} now
 * @param {string|null} [accountId] 记在留言上的账户（HTTP 模式 = 密钥所属开发者；wrangler 模式 null）
 * @returns {DecisionStmt[]}
 */
export function closeDecisionPlan(id, state, text, now, accountId = null) {
  if (!DECISION_ID_RE.test(id)) throw new HttpError(404, 'not_found');
  if (state !== 'done' && state !== 'dropped') throw new HttpError(400, 'bad_state');
  const body = invalidInput(() => cleanDecisionText(text, DECISION_LIMITS.resolutionMax, '处理结果'));
  if (!body) throw new HttpError(400, 'invalid', '结单要写处理结果');
  return [
    [CHILD_CLOSED_NOTE_SQL, [id, accountId, childClosedNote(id, state, body), now]],
    [RELEASE_PARENTS_SQL, [id, now]],
    [TOUCH_BLOCKER_SQL, [id, now]],
    [CLOSE_DECISION_SQL, [id, state, body, now]],
  ];
}

/**
 * 挂等待（`block`）。三种目标恰好给一个：
 *  - on：等一条已有的未结事项（不能是自己、不能成环），它结单时自动解除；
 *  - external：等外部（谁 / 哪里），只能 unblock 手动解除；
 *  - ask：追问维护者——新建一条待拍子事项（id `<父 id>-ask<n>`，kind 沿用父项，source 指回父项，
 *    ask = text，可带 choices），本条等它；维护者在「待拍」里看到并回答，代理据此结掉子事项后本条回到待执行。
 * 只有待执行（stage = exec）且没在等的事项能挂。
 * @param {DecisionRead} read
 * @param {string} id
 * @param {DecisionBlockTarget|null} target
 * @param {unknown} text on / external：等待说明；ask：子事项的问题正文
 * @param {number} now
 * @param {string|null} [accountId]
 * @returns {Promise<DecisionWritePlan & {blockedOn: string, child: string|null}>}
 */
export async function blockDecisionPlan(read, id, target, text, now, accountId = null) {
  const t = target && typeof target === 'object' ? target : {};
  const given = ['on', 'external', 'ask'].filter((k) => t[k] !== undefined && t[k] !== null && t[k] !== false);
  if (given.length !== 1) throw new HttpError(400, 'bad_block_target', 'on / external / ask 恰好给一个');
  if (!DECISION_ID_RE.test(id)) throw new HttpError(404, 'not_found');
  const [row] = await read(BLOCK_ROW_SQL, [id]);
  if (!row) throw new HttpError(404, 'not_found');
  if (row.state !== 'open') throw new HttpError(409, 'decision_closed');
  if (row.blocked_on) throw new HttpError(409, 'already_blocked', `已在等 ${row.blocked_on}，先 unblock`);
  const stage = decisionStage(row);
  if (stage !== 'exec') throw new HttpError(409, 'not_exec', `只有待执行的事项能挂等待（这条是 ${stage}）`);

  if (given[0] === 'ask') {
    const ask = t.ask && typeof t.ask === 'object' ? t.ask : {};
    const candidates = Array.from({ length: ASK_SEQ_TRY }, (_, i) => askChildId(id, i + 1));
    const taken = new Set((await read(`SELECT id FROM decisions WHERE id IN (${candidates.map((_, i) => `?${i + 1}`).join(', ')})`,
      candidates)).map((r) => r.id));
    const cid = candidates.find((c) => !taken.has(c));
    if (!cid) throw new HttpError(409, 'too_many_asks', `#${id} 已有 ${ASK_SEQ_TRY} 条追问`);
    const child = invalidInput(() => normalizeDecision({
      id: cid, kind: row.kind, title: ask.title, ask: text, choices: ask.choices ?? null, source: id, rec: 'weigh',
    }));
    return {
      plan: [
        [INSERT_ASK_SQL, [...insertDecisionArgs(child, now), id]],
        [BLOCK_ON_SQL, [id, cid, now, child.title]],
        [BLOCK_NOTE_SQL, [id, accountId, `追问维护者，等子事项 #${cid}：${child.title}`, now, cid]],
      ],
      check: 1,
      expect: cid,
      blockedOn: cid,
      child: cid,
    };
  }

  const note = invalidInput(() => cleanDecisionText(text, DECISION_LIMITS.noteMax, '等待说明'));
  if (!note) throw new HttpError(400, 'invalid', '要写等待说明（等什么、为什么）');
  if (given[0] === 'on') {
    const cid = typeof t.on === 'string' ? t.on.trim() : '';
    if (!DECISION_ID_RE.test(cid)) throw new HttpError(400, 'invalid', `子事项 id 不合法：${t.on}`);
    if (cid === id) throw new HttpError(400, 'invalid', '不能等自己');
    const [c] = await read('SELECT id, state FROM decisions WHERE id = ?1', [cid]);
    if (!c) throw new HttpError(404, 'not_found', `没有这条：${cid}`);
    if (c.state !== 'open') throw new HttpError(409, 'child_closed', `#${cid} 已结单，不用等`);
    if ((await read(BLOCK_CHAIN_SQL, [id, cid])).length) throw new HttpError(409, 'block_cycle', `#${cid} 本身在（间接）等 #${id}`);
    return {
      plan: [
        [BLOCK_ON_SQL, [id, cid, now, note]],
        [BLOCK_NOTE_SQL, [id, accountId, `等子事项 #${cid}：${note}`, now, cid]],
        [TOUCH_DECISION_SQL, [cid, now]],
      ],
      check: 0,
      expect: cid,
      blockedOn: cid,
      child: cid,
    };
  }
  const who = invalidInput(() => clean(t.external, DECISION_LIMITS.blockWhoMax, '外部等待对象', { required: true }));
  if (who.includes('\n')) throw new HttpError(400, 'invalid', '外部等待对象不能换行');
  const blockedOn = DECISION_EXTERNAL_PREFIX + who;
  return {
    plan: [
      [BLOCK_EXTERNAL_SQL, [id, blockedOn, now, note]],
      [BLOCK_NOTE_SQL, [id, accountId, `等外部（${who}）：${note}`, now, blockedOn]],
    ],
    check: 0,
    expect: blockedOn,
    blockedOn,
    child: null,
  };
}

/**
 * 解除等待（`unblock`）：外部等待只能这样解除；等子事项的也可以不等了直接解除。
 * @param {DecisionRead} read
 * @param {string} id
 * @param {unknown} text 为什么解除（等到了什么）
 * @param {number} now
 * @param {string|null} [accountId]
 * @returns {Promise<DecisionWritePlan & {was: string}>}
 */
export async function unblockDecisionPlan(read, id, text, now, accountId = null) {
  if (!DECISION_ID_RE.test(id)) throw new HttpError(404, 'not_found');
  const [row] = await read(BLOCK_ROW_SQL, [id]);
  if (!row) throw new HttpError(404, 'not_found');
  if (row.state !== 'open') throw new HttpError(409, 'decision_closed');
  const b = decisionBlock(row);
  if (!b) throw new HttpError(409, 'not_blocked', `#${id} 没在等`);
  const note = invalidInput(() => cleanDecisionText(text, DECISION_LIMITS.noteMax, '解除说明'));
  if (!note) throw new HttpError(400, 'invalid', '要写解除说明（等到了什么）');
  const was = row.blocked_on;
  const desc = b.kind === 'child' ? `等子事项 #${b.id}` : `等外部（${b.who}）`;
  const plan = [
    [UNBLOCK_NOTE_SQL, [id, accountId, `不再${desc}：${note}`, now, was]],
    [UNBLOCK_SQL, [id, was, now]],
  ];
  if (b.kind === 'child') plan.push([TOUCH_DECISION_SQL, [b.id, now]]);
  return { plan, check: 1, expect: null, was };
}

/**
 * Worker 端执行一个写计划（一个 batch = 一个事务）。
 * @param {object} env
 * @param {DecisionStmt[]} plan
 * @returns {Promise<Array<{meta?: {changes?: number}}>>}
 */
export function runDecisionPlan(env, plan) {
  return env.DB.batch(plan.map(([sql, args]) => env.DB.prepare(sql).bind(...args)));
}

/**
 * Worker 端的 DecisionRead。
 * @param {object} env
 * @returns {DecisionRead}
 */
export function decisionReader(env) {
  return async (sql, args) => (await env.DB.prepare(sql).bind(...args).all()).results || [];
}

/**
 * 一条事项的完整列：拍板人昵称、最近一条 claude 留言的时刻，以及反馈类事项联表取到的用户原文
 * 与附件（feedback_id / feedback_title / feedback_body / feedback_attachments；id 或 source 就是反馈 id）。列表与单条共用。
 * 等待（迁移 0033）：blocked_title = 所等子事项的标题；blocking = 仍在等本条的未结父项 [{id, title}]（JSON 文本，走部分索引）。
 */
const DECISION_COLUMNS_SQL = `SELECT d.*, a.nickname AS verdict_nick,
    (SELECT MAX(n.created_at) FROM decision_notes n WHERE n.decision_id = d.id AND n.author = 'claude') AS claude_at,
    f.id AS feedback_id, f.title AS feedback_title, f.body AS feedback_body, f.attachments AS feedback_attachments,
    b.title AS blocked_title,
    (SELECT json_group_array(json_object('id', p.id, 'title', p.title)) FROM decisions p
      WHERE p.blocked_on = d.id AND p.state = 'open') AS blocking
  FROM decisions d LEFT JOIN accounts a ON a.id = d.verdict_by
  LEFT JOIN decisions b ON b.id = d.blocked_on
  LEFT JOIN feedback f ON f.id = (SELECT x.id FROM feedback x WHERE d.kind = 'feedback' AND x.id IN (d.id, d.source) LIMIT 1)`;

/** 列表：最近的 listMax 条。 */
export const LIST_DECISIONS_SQL = `${DECISION_COLUMNS_SQL}
  ORDER BY d.created_at DESC, d.id LIMIT ${DECISION_LIMITS.listMax}`;

/**
 * 全部留言（带昵称），给 wrangler 模式的 CLI 用：它按 LIST_DECISIONS_SQL 的事项挑留言（attachNotes），窗口外的自然丢掉。
 * 不再写成 `decision_id IN (窗口子查询)`：那样要先把事项排一遍、逐条 seek，读量是留言数的近 3 倍。
 * Worker 端的全量读取见 loadDecisions（昵称另查，读量 = 留言数）。
 */
export const LIST_NOTES_SQL = `SELECT n.*, a.nickname AS nick FROM decision_notes n LEFT JOIN accounts a ON a.id = n.account_id
  ORDER BY n.created_at, n.id`;

/**
 * 一条事项在流程里的位置。wait = 本该是待执行、但挂着等待（blocked_on，迁移 0033）。
 * @param {{state: string, verdict: string|null, verdict_at: number|null, claude_at: number|null, blocked_on?: string|null}} row
 * @returns {'todo'|'explain'|'exec'|'wait'|'later'|'closed'}
 */
export function decisionStage(row) {
  if (row.state !== 'open') return 'closed';
  if (!row.verdict) return 'todo';
  // 没看懂 / 要设计图：等 Claude 补（解释或附设计图后留言），补完回到待拍。两者同在「等解释」栏。
  if (row.verdict === 'explain' || row.verdict === 'mockup') {
    return (row.claude_at || 0) > (row.verdict_at || 0) ? 'todo' : 'explain';
  }
  if (row.verdict === 'later') return 'later';
  return row.blocked_on ? 'wait' : 'exec';
}

/** 某个筛选页是否包含这条（never 页 = 所有拍成永远不做的，含已结，是长期黑名单）。 */
export function inDecisionStage(row, stage) {
  if (stage === 'all') return true;
  if (stage === 'never') return row.verdict === 'never';
  return decisionStage(row) === stage;
}

export function parseChoices(text) {
  try {
    const v = JSON.parse(text || 'null');
    return Array.isArray(v) ? v : [];
  } catch {
    return [];
  }
}

// ---- Worker 端 ----

/**
 * 列表缓存（2026-12-07 按签名缓存；2026-12-15 改成签名变了只增量读变化的部分）。
 *
 * 为什么要增量：整份列表现算一次读 ~4000 行（LIST_DECISIONS_SQL ~2600：500 条 × 每条的 claude_at / 拍板人 /
 * 反馈原文 / 阻塞关系子查询；留言 ~1400，旧的窗口子查询写法 ~3900；分享），而处理台几乎每次读取前都有写入（一天 ~200 条留言、
 * ~130 次 updated_at 变动），只按签名缓存时签名一变整份作废，一天现算 260+ 次、占 D1 免费读额度三成多。
 *
 * 机制：每个 colo 的 Cache API 里只存一份「最近快照」（固定键 LIST_CACHE_KEY），带它的签名 sig（n.u.m）、
 * 种下这条快照链的那次全量读取时刻 full，以及整份行（含留言与分享）。读取时：
 *  - 快照签名 == 当前签名 → 直接用（不读 D1）；
 *  - 签名变了 → 以快照为底只读变化：CHANGED_IDS_SQL（新事项 rowid > n、updated_at ≥ u − 回看窗口、
 *    新留言 id > m 所属的事项）重跑 DECISION_COLUMNS_SQL，新留言追加（按 id 去重），这些事项的分享重读；
 *    再按 staleDependents 把派生列受它们影响、自己却没被 touch 的行补读一次（正常写路径下为空，见那里的说明）；
 *    合并后按 created_at DESC, id 重排、截到 listMax。典型一次只读几十行（miniflare 本地 D1 实测 30–50 行，
 *    703 条事项 / 1418 条留言的规模；签名本身 3 行）；全量刷新每 colo 每 LIST_FULL_REFRESH_MS 至多一次；
 *  - 没有快照（被逐出 / 首次 / 换版本）、快照的全量已超过 LIST_FULL_REFRESH_MS、或签名倒退 → 全量 loadDecisions。
 * 增量与全量逐行一致的论证见 deltaDecisions / staleDependents；测试里一串随机写入后每步核对二者 deepEqual。
 *
 * 签名覆盖不到、靠 LIST_FULL_REFRESH_MS 兜底的变化（这期间没被 touch 的行最多旧这么久）：拍板人 / 留言人改昵称、
 * 反馈原文被改、分享签发人被降权、绕过写路径的手工 SQL（含删事项：代码里没有删除路径，删了也只等全量刷新）、
 * 写入方时钟比已提交的最大 updated_at 落后超过 LIST_UPDATED_LOOKBACK_MS。
 * 签名只认 rowid / updated_at / 留言 id 递增：事项与留言都不删，事项 created_at / title 都不改（INSERT … DO NOTHING）。
 * 改了快照形状（DECISION_COLUMNS_SQL / 留言 / 分享 / 快照字段）就把 LIST_CACHE_VERSION 加一。
 */
const LIST_CACHE_VERSION = 3;
const LIST_CACHE_KEY = `https://decisions-cache.fushi.internal/v${LIST_CACHE_VERSION}/latest`;
/** 一条快照链最多沿用多久就重新全量读一次（也是签名覆盖不到的外部变化的最长延迟）。 */
const LIST_FULL_REFRESH_MS = 30 * 60 * 1000;
/**
 * updated_at 回看窗口：写入的 updated_at 取写入方的 now，不保证按提交顺序递增（两个请求交错提交、CLI 本机时钟），
 * 晚提交却带较早 now 的写入在 updated_at > u 下会漏掉。回看 5 分钟只多读这段时间里被改过的几行。
 */
const LIST_UPDATED_LOOKBACK_MS = 5 * 60 * 1000;

/**
 * @typedef {{n: number, u: number, m: number}} DecisionsSigParts decisionsSig 的三个分量
 * @typedef {Record<string, any>} DecisionNoteRow decision_notes 的一行 + nick（留言人昵称）
 * @typedef {Record<string, any> & {id: string, created_at: number, notes: DecisionNoteRow[], shares: Map<string, string>}} DecisionListRow
 *   列表的一行：DECISION_COLUMNS_SQL 的列 + 留言（按 created_at, id 升序）+ 有效分享（file_key → token）
 * @typedef {{sig: string, full: number, rows: DecisionListRow[]}} DecisionListSnapshot
 */

/**
 * decisionsSig → 分量；格式不对给 null。
 * @param {string} sig
 * @returns {DecisionsSigParts|null}
 */
export function parseDecisionsSig(sig) {
  const p = String(sig).split('.');
  if (p.length !== 3) return null;
  const [n, u, m] = p.map(Number);
  return [n, u, m].every(Number.isSafeInteger) ? { n, u, m } : null;
}

/** @param {DecisionListSnapshot} snap @returns {string} */
function encodeSnapshot(snap) {
  return JSON.stringify({ ...snap, rows: snap.rows.map((r) => ({ ...r, shares: [...r.shares] })) });
}

/** encodeSnapshot 的逆；坏数据给 null（当没有快照，走全量）。 @param {string} text @returns {DecisionListSnapshot|null} */
function decodeSnapshot(text) {
  try {
    const s = JSON.parse(text);
    if (!s || typeof s.sig !== 'string' || !Number.isFinite(s.full) || !Array.isArray(s.rows)) return null;
    return { sig: s.sig, full: s.full, rows: s.rows.map((r) => ({ ...r, shares: new Map(r.shares) })) };
  } catch {
    return null;
  }
}

/**
 * 最近 listMax 条事项（含留言与有效分享）。Cache API 里存最近一份快照，签名变了只增量读变化的部分（见上）。
 * @param {object} env
 * @param {string|null} [sig] 调用方已经取过的 decisionsSig；不传就现取一次（必须在读列表之前取：快照只能标得比内容旧）
 * @param {number} [now] 当前时刻（ms），判断快照链是否该全量刷新
 * @returns {Promise<DecisionListRow[]>}
 */
export async function listDecisions(env, sig = null, now = Date.now()) {
  const cache = typeof caches !== 'undefined' ? caches.default : null;
  if (!cache) return loadDecisions(env);
  const cur = sig ?? await decisionsSig(env);
  const hit = await cache.match(LIST_CACHE_KEY);
  const snap = hit ? decodeSnapshot(await hit.text()) : null;
  const fresh = snap && now - snap.full < LIST_FULL_REFRESH_MS;
  if (fresh && snap.sig === cur) return snap.rows;
  const from = fresh ? parseDecisionsSig(snap.sig) : null;
  const to = parseDecisionsSig(cur);
  // rowid / 留言 id 倒退（库被恢复 / 别的请求刚存了更新的快照而本次签名取得更早）就不拿它当底，全量读。
  // u 不要求单调：晚提交的写入把持有最大值的那行改回较早的 updated_at 时 MAX 会变小，增量照样从快照的 u 回看。
  const usable = from && to && to.n >= from.n && to.m >= from.m;
  const rows = usable ? await deltaDecisions(env, snap.rows, from) : await loadDecisions(env);
  await cache.put(LIST_CACHE_KEY, new Response(encodeSnapshot({ sig: cur, full: usable ? snap.full : now, rows }), {
    headers: { 'Content-Type': 'application/json', 'Cache-Control': `max-age=${LIST_FULL_REFRESH_MS / 1000}` },
  }));
  return rows;
}

/** 留言不联表取昵称（逐条查 accounts 会让读量翻倍），昵称按去重后的账户另查一次。 */
const ALL_NOTES_SQL = 'SELECT * FROM decision_notes';
const NOTE_NICKS_SQL = 'SELECT id, nickname FROM accounts WHERE id IN (SELECT value FROM json_each(?1))';

/**
 * 签名 (n, u, m) 之后变过的事项 id：新事项、updated_at ≥ ?2 的、有新留言的。三段各走 rowid / decisions_updated /
 * 留言主键的范围扫描，只读变化的行。?2 由调用方减掉回看窗口。
 */
const CHANGED_IDS_SQL = `SELECT id FROM decisions WHERE rowid > ?1
  UNION SELECT id FROM decisions WHERE updated_at >= ?2
  UNION SELECT decision_id FROM decision_notes WHERE id > ?3`;
const CHANGED_DECISIONS_SQL = `${DECISION_COLUMNS_SQL} WHERE d.id IN (${CHANGED_IDS_SQL})`;
const CHANGED_SHARES_SQL = `${LIVE_SHARES_SQL} AND s.decision_id IN (${CHANGED_IDS_SQL})`;
/** 新留言，加上新事项的全部留言（留言表没有外键，wrangler CLI 能先给还不存在的 id 留言）。新增的少，联表取昵称。 */
const NEW_NOTES_SQL = `SELECT n.*, a.nickname AS nick FROM decision_notes n LEFT JOIN accounts a ON a.id = n.account_id WHERE n.id > ?1
  UNION SELECT n.*, a.nickname AS nick FROM decision_notes n LEFT JOIN accounts a ON a.id = n.account_id
    WHERE n.decision_id IN (SELECT id FROM decisions WHERE rowid > ?2)`;
const DECISIONS_BY_IDS_SQL = `${DECISION_COLUMNS_SQL} WHERE d.id IN (SELECT value FROM json_each(?1))`;

/**
 * 留言排序：与 LIST_NOTES_SQL 的 ORDER BY n.created_at, n.id 同序。
 * @param {DecisionNoteRow} a
 * @param {DecisionNoteRow} b
 * @returns {number}
 */
function noteOrder(a, b) {
  return a.created_at - b.created_at || a.id - b.id;
}

/**
 * 列表排序：与 LIST_DECISIONS_SQL 的 ORDER BY d.created_at DESC, d.id 同序（id 只含 ASCII，与 BINARY 排序一致）。
 * @param {{id: string, created_at: number}} a
 * @param {{id: string, created_at: number}} b
 * @returns {number}
 */
function decisionOrder(a, b) {
  return b.created_at - a.created_at || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);
}

/**
 * 不经缓存从 D1 现读列表（全量）。留言整表扫一遍（读量 = 留言数），在 JS 里挑进窗口；
 * 原来的 `decision_id IN (窗口子查询)` 写法要先排一遍事项、逐条 seek、再逐条联 accounts，读量是留言数的近 3 倍。
 * @param {object} env
 * @returns {Promise<DecisionListRow[]>}
 */
export async function loadDecisions(env) {
  const [items, notes, shares] = await Promise.all([
    env.DB.prepare(LIST_DECISIONS_SQL).all(),
    readAllNotes(env),
    activeDecisionShares(env),
  ]);
  const byId = new Map();
  for (const n of notes) {
    if (!byId.has(n.decision_id)) byId.set(n.decision_id, []);
    byId.get(n.decision_id).push(n);
  }
  return (items.results || []).map((r) => ({
    ...r, notes: (byId.get(r.id) || []).sort(noteOrder), shares: shares.get(r.id) || new Map(),
  }));
}

/**
 * 全部留言，带 nick（留言人昵称；没有账户或账户已删为 null，与 LEFT JOIN 同义）。
 * @param {object} env
 * @returns {Promise<DecisionNoteRow[]>}
 */
async function readAllNotes(env) {
  const notes = (await env.DB.prepare(ALL_NOTES_SQL).all()).results || [];
  const ids = [...new Set(notes.map((n) => n.account_id).filter((a) => a != null))];
  const nicks = new Map();
  if (ids.length) {
    for (const a of (await env.DB.prepare(NOTE_NICKS_SQL).bind(JSON.stringify(ids)).all()).results || []) nicks.set(a.id, a.nickname);
  }
  return notes.map((n) => ({ ...n, nick: n.account_id != null && nicks.has(n.account_id) ? nicks.get(n.account_id) : null }));
}

/**
 * 以快照 base（签名 since 时的列表）为底，只读之后变化的部分，得到与 loadDecisions 逐行相同的列表。
 *
 * 每列为什么在增量下仍对（「变了的行」= CHANGED_IDS_SQL 选中的，整行重跑 DECISION_COLUMNS_SQL）：
 *  - d.* 本身：所有写 decisions 的语句都刷新 updated_at（SET_VERDICT / CLOSE / 附件 / 分享 touch / 挂与解等待 /
 *    RELEASE_PARENTS / TOUCH_BLOCKER），新事项 rowid 递增 → 都在变了的行里。
 *  - claude_at：只随该事项的新留言变；新留言 id > m 所属事项在变了的行里（加留言不刷新 updated_at，靠这一段）。
 *  - blocked_title：= 所等事项的标题。本行的 blocked_on 变了本行就被 touch；被等的那条标题不改，
 *    但它若是新插入的（原来不存在，标题为 null）或标题与快照不同，staleDependents 补读本行。
 *  - blocking：= 等本条的未结父项。父项挂上 / 解除 / 结单 / 被子项结单释放时，写路径都 touch 了本条
 *    （BLOCK_ON 带 TOUCH_DECISION、UNBLOCK 带 TOUCH_DECISION、结单带 TOUCH_BLOCKER、释放父项时本条自己在结单），
 *    即便如此 staleDependents 仍按「变了的父项」的新旧 blocked_on 核一遍，不依赖 touch。
 *  - 留言：只增不改不删，按 id > m 追加、按 id 去重（快照内容可能比它的签名新，重复读到的不会重复加）；
 *    新事项另读它的全部留言。
 *  - 分享：签发（真的新建时）、撤销都 touch 事项 → 变了的行的分享重读，其余沿用快照。
 *  - verdict_nick / 留言 nick / feedback_*：外部表，只随本行被 touch 时刷新，其余靠全量刷新兜底。
 * 窗口：created_at 不改、事项不删，窗口外的旧事项永远进不了窗口，所以合并后按同一顺序截到 listMax 就是全量的窗口；
 * 变了但在窗口外的行排在快照全部行之后，截断时自然掉出（连同它不完整的留言）。
 * @param {object} env
 * @param {DecisionListRow[]} base
 * @param {DecisionsSigParts} since
 * @returns {Promise<DecisionListRow[]>}
 */
async function deltaDecisions(env, base, since) {
  const changedArgs = [since.n, since.u - LIST_UPDATED_LOOKBACK_MS, since.m];
  const [changedRes, notesRes, sharesRes] = await Promise.all([
    env.DB.prepare(CHANGED_DECISIONS_SQL).bind(...changedArgs).all(),
    env.DB.prepare(NEW_NOTES_SQL).bind(since.m, since.n).all(),
    env.DB.prepare(CHANGED_SHARES_SQL).bind(...changedArgs).all(),
  ]);
  /** @type {Map<string, Record<string, any>>} */
  const changed = new Map((changedRes.results || []).map((r) => [r.id, r]));
  const extra = staleDependents(base, changed);
  if (extra.length) {
    for (const r of (await env.DB.prepare(DECISIONS_BY_IDS_SQL).bind(JSON.stringify(extra)).all()).results || []) changed.set(r.id, r);
  }

  const shares = new Map();
  for (const s of sharesRes.results || []) {
    if (!shares.has(s.decision_id)) shares.set(s.decision_id, new Map());
    shares.get(s.decision_id).set(s.file_key, s.token);
  }
  const ids = new Set((changedRes.results || []).map((r) => r.id));
  /** @type {Map<string, DecisionListRow>} */
  const rows = new Map(base.map((r) => [r.id, r]));
  for (const r of changed.values()) {
    const prev = rows.get(r.id);
    // 只有 CHANGED_IDS 选中的行重读了分享；staleDependents 补读的行自己没被 touch，分享沿用快照。
    rows.set(r.id, {
      ...r,
      notes: prev ? prev.notes : [],
      shares: ids.has(r.id) ? shares.get(r.id) || new Map() : prev ? prev.shares : new Map(),
    });
  }
  /** @type {Map<string, Map<number, DecisionNoteRow>>} */
  const added = new Map();
  for (const n of notesRes.results || []) {
    if (!rows.has(n.decision_id)) continue;
    if (!added.has(n.decision_id)) added.set(n.decision_id, new Map(rows.get(n.decision_id).notes.map((x) => [x.id, x])));
    added.get(n.decision_id).set(n.id, n);
  }
  for (const [id, notes] of added) rows.set(id, { ...rows.get(id), notes: [...notes.values()].sort(noteOrder) });
  return [...rows.values()].sort(decisionOrder).slice(0, DECISION_LIMITS.listMax);
}

/**
 * 快照里自己没变、派生列却受变了的行影响的行（要补读）。正常写路径都会 touch 两端，这里通常为空；
 * 它让增量的正确性不依赖每条写路径都记得 touch。
 *  - blocking（等本条的未结父项 [{id, title}]）：快照里列着的父项变了，且不再「未结、仍等本条、同标题」；
 *    或变了的未结父项现在等本条，而快照的 blocking 里没有它（或标题不同）。
 *  - blocked_title：本条所等的那条变了且标题与快照不同（含所等的那条是新插入的）。
 * 只看快照里的行：窗口外的行不出现在结果里。
 * @param {DecisionListRow[]} base
 * @param {Map<string, Record<string, any>>} changed
 * @returns {string[]}
 */
function staleDependents(base, changed) {
  const byId = new Map(base.map((r) => [r.id, r]));
  const out = new Set();
  for (const p of changed.values()) {
    if (p.state !== 'open' || !p.blocked_on || changed.has(p.blocked_on)) continue;
    const t = byId.get(p.blocked_on);
    if (t && !parseBlocking(t.blocking).some((e) => e.id === p.id && e.title === p.title)) out.add(t.id);
  }
  for (const x of base) {
    if (changed.has(x.id)) continue;
    const parentMoved = parseBlocking(x.blocking).some((e) => {
      const p = changed.get(e.id);
      return p && !(p.state === 'open' && p.blocked_on === x.id && p.title === e.title);
    });
    const target = x.blocked_on ? changed.get(x.blocked_on) : null;
    if (parentMoved || (target && target.title !== x.blocked_title)) out.add(x.id);
  }
  return [...out];
}

/** 行的当前决定，写成表单 v 的形式（'' 表示未拍）。乐观锁拿它和提交方的 base 比。 */
export function verdictValue(row) {
  if (!row.verdict) return '';
  return row.verdict === 'choice' ? `choice:${row.choice}` : row.verdict;
}

/**
 * 网页表单：拍板（v）并 / 或留言（text）。v = 'note' 只留言；'clear' 撤销决定。
 * 「没看懂」不带留言也收（代理会按标题和原文补背景），但页面提示写清哪里没看懂。
 *
 * 并发：base = 提交方页面上看到的决定（verdictValue 形式）。给了 base 就走乐观锁——别人在这期间改过决定
 * （且改成的不是同一个决定）→ 409 verdict_conflict，决定和留言都不写，页面换成最新的卡让人重看。
 * 只留言不改决定时不需要锁（留言只增不改）。不带 base（旧页面）退回原来的直接覆盖。
 */
export async function submitDecision(env, dev, id, { v, text, base = null }, now) {
  if (!DECISION_ID_RE.test(id)) throw new HttpError(404, 'not_found');
  const row = await env.DB.prepare('SELECT * FROM decisions WHERE id = ?1').bind(id).first();
  if (!row) throw new HttpError(404, 'not_found');
  if (row.state !== 'open') throw new HttpError(409, 'decision_closed');
  let body;
  try {
    body = cleanDecisionText(text);
  } catch {
    throw new HttpError(400, 'note_too_long');
  }
  const stmts = [];
  let locked = false;
  if (v && v !== 'note') {
    let verdict = v;
    let choice = null;
    if (v.startsWith('choice:')) {
      verdict = 'choice';
      choice = v.slice(7);
      if (!parseChoices(row.choices).some((c) => c.key === choice)) throw new HttpError(400, 'bad_choice');
    } else if (v === 'clear') {
      verdict = null;
    } else if (!(v in DECISION_VERDICTS) || v === 'choice') {
      throw new HttpError(400, 'bad_verdict');
    } else if (v === 'do' && parseChoices(row.choices).length) {
      throw new HttpError(400, 'bad_choice');
    }
    const target = verdict === 'choice' ? `choice:${choice}` : (verdict || '');
    if (base !== null && base !== verdictValue(row)) {
      // 页面看到的已经过时：别人改成的正好是同一个决定就当成功（不重复写），否则冲突。
      if (target !== verdictValue(row)) throw new HttpError(409, 'verdict_conflict');
    } else if (base !== null) {
      locked = true;
      stmts.push(env.DB.prepare(SET_VERDICT_IF_SQL)
        .bind(id, verdict, choice, verdict ? dev.id : null, verdict ? now : null, now, base));
    } else {
      stmts.push(env.DB.prepare(SET_VERDICT_SQL).bind(id, verdict, choice, verdict ? dev.id : null, verdict ? now : null, now));
    }
  } else if (!body) {
    return;
  }
  if (locked) {
    // 读到行之后、写之前别人又改了：条件 UPDATE 不命中。先单独写决定，命中了才写留言，免得留言跟着一个没生效的决定。
    const r = await stmts.shift().run();
    if (!r.meta || r.meta.changes !== 1) throw new HttpError(409, 'verdict_conflict');
  }
  if (body) stmts.push(env.DB.prepare(ADD_NOTE_SQL).bind(id, 'dev', dev.id, body, now));
  if (stmts.length) await env.DB.batch(stmts);
}

// ---- 页面（devconsole 套 layout） ----
//
// 渐进增强：服务端一次渲染全部事项（最多 listMax 条），按栏用 hidden 过滤；没有脚本时表单照常 303 回原栏。
// 有脚本时（decisions_client.js）：切栏在本地做、拍板 / 留言走 fetch 只换那一张卡、带撤销提示和键盘快捷键，
// 并定时用签名比对同步 Claude 新写的事项与留言——全程不刷新页面。

function fmtTime(ms) {
  return ms ? new Date(ms).toISOString().replace('T', ' ').slice(0, 16) + ' UTC' : '';
}

function sourceHtml(src) {
  if (!src) return '';
  return src.split(/\s*·\s*/).map((p) => {
    if (!/^https:\/\//.test(p)) return `<span>${esc(p)}</span>`;
    const m = /github\.com\/[^/]+\/[^/]+\/(pull|issues)\/(\d+)/.exec(p);
    const label = m ? `${m[1] === 'pull' ? 'PR' : 'Issue'} #${m[2]}` : p;
    return `<a href="${esc(p)}" rel="noopener noreferrer" target="_blank">${esc(label)}</a>`;
  }).join(' · ');
}

/**
 * 原文：写入方给的 original 优先，否则反馈类事项用联表取到的用户标题 + 正文。都是不可信数据，只转义展示。
 * @param {{original?: string|null, feedback_title?: string|null, feedback_body?: string|null}} row
 * @returns {string|null}
 */
export function decisionOriginal(row) {
  if (row.original) return row.original;
  const parts = [row.feedback_title, row.feedback_body].map((s) => (s || '').trim()).filter(Boolean);
  return parts.length ? parts.join('\n\n') : null;
}

/**
 * 原文里能直接嵌的外链图片的来源白名单：GitHub 的 PR / issue 附件（user-attachments 302 到固定 S3 桶）
 * 与 githubusercontent。只放行这些，避免不可信原文把维护者的浏览器引去任意站点；页面 CSP 的 img-src 同此表。
 */
export const ORIGINAL_IMAGE_ORIGINS = Object.freeze([
  'https://github.com', 'https://github-production-user-asset-6210df.s3.amazonaws.com',
  'https://user-images.githubusercontent.com', 'https://private-user-images.githubusercontent.com',
  'https://raw.githubusercontent.com', 'https://camo.githubusercontent.com',
]);
const ORIGINAL_IMAGES_MAX = 8;

function allowedImageUrl(raw) {
  let u;
  try {
    u = new URL(raw.replace(/&amp;/g, '&'));
  } catch {
    return null;
  }
  if (u.protocol !== 'https:' || !ORIGINAL_IMAGE_ORIGINS.includes(u.origin)) return null;
  if (u.origin === 'https://github.com' && !u.pathname.startsWith('/user-attachments/assets/')) return null;
  return u.href;
}

/**
 * 原文（Markdown / HTML）里的图片：只认 `![alt](url)` 与 `<img src="url">` 两种写法（GitHub 里裸附件链接
 * 多是视频，不当图片），按白名单过滤、去重，最多 ORIGINAL_IMAGES_MAX 张。
 * @param {string|null} text
 * @returns {string[]}
 */
export function originalImageUrls(text) {
  if (!text) return [];
  const out = [];
  const re = /!\[[^\]]*\]\(\s*<?(https:\/\/[^\s)>]+)>?(?:\s+"[^"]*")?\s*\)|<img\b[^>]*?\bsrc\s*=\s*["'](https:\/\/[^"']+)["']/gi;
  for (const m of text.matchAll(re)) {
    const url = allowedImageUrl(m[1] || m[2]);
    if (url && !out.includes(url)) out.push(url);
    if (out.length >= ORIGINAL_IMAGES_MAX) break;
  }
  return out;
}

/** 反馈附件 JSON → 截图槽位与视频槽位（坏 JSON 当没有附件）。 */
function feedbackMedia(raw) {
  let list;
  try {
    list = JSON.parse(raw || '[]');
  } catch {
    list = [];
  }
  if (!Array.isArray(list)) list = [];
  const ok = (a) => a && typeof a.slot === 'string' && /^[a-z][0-9]$/.test(a.slot);
  return {
    shots: list.filter((a) => ok(a) && a.kind === 'screenshot').map((a) => a.slot),
    video: list.some((a) => ok(a) && a.kind === 'video'),
  };
}

/** 原文块：默认展开（维护者要求直接看到原文），点标题收起。文字下面是图片：反馈截图走本站附件接口，其余取原文里的白名单外链。 */
function originalHtml(row) {
  const text = decisionOriginal(row);
  const fid = row.feedback_id;
  const media = fid ? feedbackMedia(row.feedback_attachments) : { shots: [], video: false };
  const imgs = [
    ...media.shots.map((slot) => [`/dev/f/${fid}/a/${slot}`, `截图 ${slot}`]),
    ...originalImageUrls(row.original).map((u, i) => [u, `原文图片 ${i + 1}`]),
  ];
  if (!text && !imgs.length && !media.video) return '';
  const shots = imgs.map(([src, alt], i) => lightboxImage({
    id: `d-${row.id}-o${i}`, src, alt, imgAttrs: 'loading="lazy" referrerpolicy="no-referrer"',
  })).join('');
  const links = fid ? `<p class="dorig-links"><a href="/dev/f/${esc(fid)}" target="_blank">${
    media.video ? '反馈详情（含视频）' : '反馈详情'}</a></p>` : '';
  return `<details class="dorig" open><summary>原文</summary>${text ? `<div class="body">${esc(text)}</div>` : ''}${
    shots ? `<div class="dshots">${shots}</div>` : ''}${links}</details>`;
}

const STAGE_LABEL = {
  todo: '待拍', explain: '等 Claude 解释', mockup: '等 Claude 画设计图', exec: '等 Claude 执行', wait: '等待中', later: '挂着', closed: '已结',
};

/**
 * 指向另一张卡的链接：无脚本时去「全部」栏定位；有脚本时 decisions_client.js 按 data-goto 切到那张卡所在的栏。
 * @param {string} id
 * @param {string} label
 * @returns {string}
 */
function gotoLink(id, label) {
  return `<a href="/dev/decisions?stage=all#d-${esc(id)}" class="dgoto" data-goto="${esc(id)}">${esc(label)}</a>`;
}

/**
 * 等待徽章：「等：<子事项标题>」（可点）或「等外部：<谁>」；鼠标悬停看等待说明。没在等返回 ''。
 * 只在 stage = wait 时显示（挂着等待但被改了决定的事项不显示，免得和 stage 徽章打架）。
 * @param {Record<string, any>} row
 * @param {string} stage
 * @returns {string}
 */
function waitBadge(row, stage) {
  const b = decisionBlock(row);
  if (!b || stage !== 'wait') return '';
  const tip = `${row.blocked_note || ''}${row.blocked_at ? `（${fmtTime(row.blocked_at)} 起）` : ''}`;
  const what = b.kind === 'child' ? `等：${gotoLink(b.id, row.blocked_title || `#${b.id}`)}` : `等外部：${esc(b.who)}`;
  return `<span class="badge stage-wait" title="${esc(tip)}">${what}</span>`;
}

/** 子事项卡上的「阻塞着 <父项>」（每个还在等它的未结父项一个）。 */
function blockingBadges(row) {
  return parseBlocking(row.blocking)
    .map((p) => `<span class="badge dblocking">阻塞着 ${gotoLink(p.id, p.title)}</span>`).join('');
}

/** 决定按钮：值、文案、样式、快捷键。「做」/ 方案的快捷键是数字 1…6。 */
const VERDICT_BUTTONS = [
  ['skip', '不做', 'v-skip', 'x'], ['later', '以后', 'v-later', 'l'], ['never', '永远不做', 'v-never', 'n'],
  ['explain', '没看懂', 'v-explain', 'e'], ['mockup', '要设计图', 'v-mockup', 'd'], ['delegate', '你定', 'v-delegate', 'y'],
];

function verdictText(row) {
  if (!row.verdict) return '';
  if (row.verdict === 'choice') {
    const c = parseChoices(row.choices).find((x) => x.key === row.choice);
    return `选「${c ? c.label : row.choice}」`;
  }
  return `「${DECISION_VERDICTS[row.verdict]}」`;
}

/**
 * 卡片的内容版本：updated_at 随决定 / 结单变化，留言只增不删，条数变了就是有新留言。
 * @param {{updated_at: number, notes: unknown[]}} row
 * @returns {string}
 */
export function decisionVersion(row) {
  return `${row.updated_at || 0}.${row.notes.length}`;
}

function card(row, back, { hidden = false } = {}) {
  const stage = decisionStage(row);
  const asked = row.verdict === 'explain' || row.verdict === 'mockup';
  const reexplained = asked && stage === 'todo';
  const choices = parseChoices(row.choices);
  const current = verdictValue(row);
  const btn = (v, label, cls, key) => `<button name="v" value="${esc(v)}" class="vb ${cls}${current === v ? ' on' : ''}" data-key="${
    esc(key)}" title="${esc(label)}（快捷键 ${esc(key.toUpperCase())}）">${esc(label)}<kbd>${esc(key.toUpperCase())}</kbd></button>`;
  const verdictButtons = [
    ...(choices.length
      ? choices.map((c, i) => btn(`choice:${c.key}`, c.label, 'v-do', String(i + 1)))
      : [btn('do', '做', 'v-do', '1')]),
    ...VERDICT_BUTTONS.map(([v, label, cls, key]) => btn(v, label, cls, key)),
  ].join('');
  const notes = row.notes.map((n) => `<div class="msg${n.author === 'claude' ? ' claude' : ' dev'}"><b>${
    esc(n.author === 'claude' ? 'Claude' : (n.nick || '开发者'))}</b> <span class="muted">${esc(fmtTime(n.created_at))}</span>
<div class="body">${esc(n.body)}</div></div>`).join('');
  const closed = stage === 'closed';
  const form = closed ? '' : `<form method="post" action="/dev/d/${esc(row.id)}" class="dform">
<input type="hidden" name="back" value="${esc(back)}">
<input type="hidden" name="base" value="${esc(current)}">
<textarea name="text" rows="2" maxlength="${DECISION_LIMITS.noteMax}" aria-label="留言" placeholder="${
  row.verdict === 'explain' ? '哪里没看懂？写下来 Claude 针对着解释'
    : row.verdict === 'mockup' ? '想看哪部分的设计图？写下来 Claude 照着画（比如两个方案各画一张）' : '可选：补充说明，随下面的决定一起提交（Ctrl+Enter 只发留言）'}"></textarea>
<div class="vrow">${verdictButtons}<span class="vsp"></span>${
  row.verdict ? '<button name="v" value="clear" class="vb v-clear" data-key="u" title="撤销决定（快捷键 U）">撤销决定</button>' : ''
}<button name="v" value="note" class="vb v-note" title="只发留言，不改决定（Ctrl+Enter）">只留言</button></div>
</form>
<form method="post" action="/dev/d/${esc(row.id)}/files" enctype="multipart/form-data" class="dupload">
<input type="hidden" name="back" value="${esc(back)}">
<label class="dpick">上传附件<input type="file" name="file" multiple accept="${esc(UPLOAD_ACCEPT)}"></label>
<span class="muted">也可以把文件拖到这张卡上，或在留言框里粘贴截图（html / md / txt / 图片，单个 ≤ 10 MB）</span>
<noscript><button class="vb">上传</button></noscript>
</form>`;
  return `<article class="card dcard st-${esc(row.verdict || 'none')}${closed ? ' closed' : ''}${stage === 'wait' ? ' waiting' : ''}" id="d-${esc(row.id)}" data-id="${
    esc(row.id)}" data-stage="${esc(stage)}" data-never="${row.verdict === 'never' ? 1 : 0}" data-verdict="${esc(current)}" data-v="${
    esc(decisionVersion(row))}" tabindex="-1"${hidden ? ' hidden' : ''}>
<div class="dhead"><span class="badge">${esc(DECISION_KINDS[row.kind] || row.kind)}</span>
<span class="badge rec-${esc(row.rec)}">${esc(DECISION_RECS[row.rec] || row.rec)}</span>
${waitBadge(row, stage) || `<span class="badge stage-${esc(stage)}${reexplained ? ' re' : ''}">${esc(reexplained
    ? (row.verdict === 'mockup' ? '设计图已附上，请重拍' : '已补充解释，请重拍')
    : STAGE_LABEL[stage === 'explain' && row.verdict === 'mockup' ? 'mockup' : stage])}</span>`}${blockingBadges(row)}
<span class="muted">${sourceHtml(row.source)}</span> <span class="muted">#${esc(row.id)}</span></div>
<h3>${esc(row.title)}</h3>
<div class="body">${esc(row.ask)}</div>
${originalHtml(row)}
${filesHtml(row, back)}
${row.pros || row.cons ? `<div class="pc">${row.pros ? `<div><b class="up">好处</b> ${esc(row.pros)}</div>` : ''}${
    row.cons ? `<div><b class="err">代价</b> ${esc(row.cons)}</div>` : ''}</div>` : ''}
${row.resolution ? `<div class="card ai"><b>处理结果（${esc(row.state === 'dropped' ? '撤回' : '已结')}）</b><div class="body">${esc(row.resolution)}</div></div>` : ''}
${row.verdict ? `<p class="muted dverdict">${esc(row.verdict_nick || '开发者')} 定为${esc(verdictText(row))} · ${esc(fmtTime(row.verdict_at))}</p>` : ''}
${stage === 'wait' && row.blocked_note ? `<p class="dwait"><b>等待说明</b> ${esc(row.blocked_note)} <span class="muted">· ${
    esc(fmtTime(row.blocked_at))} 起</span></p>` : ''}
${notes}
${form}
</article>`;
}

/**
 * 给客户端的一条：卡片 HTML（不带 hidden，由客户端按当前栏过滤）+ 过滤所需的字段。
 * @returns {{id: string, v: string, stage: string, never: boolean, html: string}}
 */
export function decisionItem(row) {
  return { id: row.id, v: decisionVersion(row), stage: decisionStage(row), never: row.verdict === 'never', html: card(row, 'todo') };
}

/** 单条（含拍板人昵称、claude_at 与留言），拍板后回给客户端换卡用。 */
export async function getDecision(env, id) {
  const [r, notes, shares] = await Promise.all([
    env.DB.prepare(`${DECISION_COLUMNS_SQL} WHERE d.id = ?1`).bind(id).first(),
    env.DB.prepare(`SELECT n.*, a.nickname AS nick FROM decision_notes n LEFT JOIN accounts a ON a.id = n.account_id
      WHERE n.decision_id = ?1 ORDER BY n.created_at, n.id`).bind(id).all(),
    activeDecisionShares(env, id),
  ]);
  if (!r) throw new HttpError(404, 'not_found');
  return { ...r, notes: notes.results || [], shares: shares.get(id) || new Map() };
}

/**
 * 整个拍板台的变化签名：最大事项 rowid + 最晚 updated_at + 最大留言 id。任何写入（新事项、拍板、留言、结单、
 * 附件、分享）都会改变它（事项与留言都不删；新事项 rowid 递增，其余写入都刷新 updated_at）。
 * 客户端轮询时带上次的签名，没变就不回列表；它也标着列表快照对应的版本（增量从它往后读，见 listDecisions）。三项都走索引（迁移 0032），每次只读几行。
 * @returns {Promise<string>}
 */
export async function decisionsSig(env) {
  const r = await env.DB.prepare(`SELECT (SELECT COALESCE(MAX(rowid), 0) FROM decisions) AS n,
      (SELECT COALESCE(MAX(updated_at), 0) FROM decisions) AS u,
      (SELECT COALESCE(MAX(id), 0) FROM decision_notes) AS m`).first();
  return `${r.n}.${r.u}.${r.m}`;
}

/** GET /dev/decisions.json?sig=… 的响应体。 */
export async function decisionsPayload(env, sig) {
  const now = await decisionsSig(env);
  if (sig && sig === now) return { sig: now, same: true };
  return { sig: now, items: (await listDecisions(env, now)).map(decisionItem) };
}

export const DECISIONS_STYLE = `
.dtop{display:flex;align-items:baseline;justify-content:space-between;gap:12px}
.dtop #dsync{font-size:12px}
.legend{font-size:13px;margin:4px 0}
.legend summary{cursor:pointer}
.legend div{display:flex;flex-wrap:wrap;gap:2px 14px;margin-top:4px}
kbd{display:inline-block;min-width:1.4em;padding:0 4px;margin-left:6px;border:1px solid currentColor;border-radius:4px;
  font:11px/1.4 ui-monospace,Consolas,monospace;text-align:center;opacity:.55}
.legend kbd{margin:0 4px 0 0}
@media (hover:none){.vb kbd{display:none}}
#dtabs{position:sticky;top:0;z-index:5;background:var(--bg);padding:8px 0;margin:8px 0 0}
.dcard{border-left:4px solid var(--line);scroll-margin-top:64px;transition:opacity .18s,transform .18s,box-shadow .15s}
.dcard:focus{outline:none}
.dcard.cur{box-shadow:0 0 0 2px var(--accent)}
.dcard.st-do,.dcard.st-choice{border-left-color:var(--ok)}
.dcard.st-skip{border-left-color:var(--muted)}
.dcard.st-never{border-left-color:#c0392b}
.dcard.st-later{border-left-color:#c98a00}
.dcard.st-explain,.dcard.st-mockup{border-left-color:var(--c2)}
.dcard.st-delegate{border-left-color:#7a57c2}
.dcard.closed{opacity:.75}
.dcard.busy{opacity:.6;pointer-events:none}
.dcard.leaving{opacity:0;transform:translateX(24px)}
.dcard.fresh{animation:dflash 1.2s ease-out}
@keyframes dflash{from{box-shadow:0 0 0 3px var(--c2)}to{box-shadow:0 0 0 0 transparent}}
@media (prefers-reduced-motion:reduce){.dcard{transition:none}.dcard.fresh{animation:none}}
.dcard h3{margin:6px 0;font-size:16px}
.dhead{display:flex;flex-wrap:wrap;gap:6px;align-items:baseline;font-size:13px}
.dhead a{color:var(--c2)}
.badge.stage-todo{border-color:var(--accent);color:var(--accent)}
.badge.stage-todo.re{background:var(--accent);color:#fff}
.badge.stage-explain{border-color:var(--c2);color:var(--c2)}
.badge.stage-exec{border-color:var(--ok);color:var(--ok)}
:root{--wait:#9a6700}
@media (prefers-color-scheme:dark){:root{--wait:#e3b341}}
.badge.stage-wait{border-color:var(--wait);color:var(--wait);white-space:normal}
.badge.stage-wait a,.badge.dblocking a{color:inherit;text-decoration:underline}
.badge.dblocking{border-style:dashed;border-color:var(--wait);color:var(--wait);white-space:normal}
.dcard.waiting{border-left-color:var(--wait)}
.dwait{margin:6px 0 0;font-size:14px}
.dwait b{color:var(--wait)}
.pc{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:4px 12px;margin-top:8px;font-size:14px}
.msg.claude{border-color:var(--c2)}
.dorig{margin-top:8px;padding:6px 10px;border:1px dashed var(--line);border-radius:8px;font-size:14px}
.dorig summary{cursor:pointer;color:var(--muted);font-size:13px}
.dorig[open] summary{margin-bottom:4px}
.dorig .body{max-height:24em;overflow:auto}
.dshots{display:flex;flex-wrap:wrap;gap:8px;margin-top:8px}
.dshots img{display:block;max-width:220px;max-height:320px;border:1px solid var(--line);border-radius:8px}
.dorig-links{margin:6px 0 0;font-size:13px}
.dfiles{margin-top:8px;font-size:14px}
.dfile{margin-top:6px}
.dfile summary{cursor:pointer;font-size:13px;color:var(--muted)}
.dfhead{display:flex;flex-wrap:wrap;gap:6px;align-items:center}
.dshare{display:inline;margin:0}
.dshared{display:inline-flex;flex-wrap:wrap;gap:6px;align-items:center}
.dshare .vb,.dshared .vb{padding:2px 10px;font-size:13px;margin:0}
.dsharelink{color:var(--c2)}
.dfile img{display:block;margin-top:4px;max-width:min(100%,480px);max-height:360px;border:1px solid var(--line);border-radius:8px}
.dupload{display:flex;flex-wrap:wrap;gap:8px;align-items:center;margin-top:8px;font-size:13px}
.dpick{display:inline-block;padding:4px 10px;border:1px dashed var(--line);border-radius:8px;cursor:pointer}
.dpick:hover{border-color:var(--fg)}
.dpick input{position:absolute;width:1px;height:1px;opacity:0;pointer-events:none}
.dpick:focus-within{outline:2px solid var(--accent)}
.dcard.dragover{box-shadow:0 0 0 3px var(--c2);background:color-mix(in srgb,var(--c2) 8%,transparent)}
.dfile iframe{display:block;width:100%;height:520px;margin-top:4px;border:1px solid var(--line);border-radius:8px;background:#fff;resize:vertical}
.dform textarea{min-height:0;margin-top:10px;resize:vertical}
.vrow{display:flex;flex-wrap:wrap;gap:6px;align-items:center;margin-top:8px}
.vrow button{margin:0}
.vsp{flex:1}
.vb{padding:6px 12px;font-size:14px;background:transparent;color:var(--fg);border:1px solid var(--line)}
.vb:hover{border-color:var(--fg)}
.vb.on{color:#fff}
.vb.v-do.on{background:var(--ok);border-color:var(--ok)}
.vb.v-skip.on{background:var(--muted);border-color:var(--muted)}
.vb.v-never{border-style:dashed}
.vb.v-never.on{background:#c0392b;border-color:#c0392b;border-style:solid}
.vb.v-later.on{background:#c98a00;border-color:#c98a00}
.vb.v-explain.on,.vb.v-mockup.on{background:var(--c2);border-color:var(--c2)}
.vb.v-delegate.on{background:#7a57c2;border-color:#7a57c2}
.vb.v-clear,.vb.v-note{color:var(--muted)}
#dtoast{position:fixed;left:50%;bottom:20px;transform:translateX(-50%);z-index:10;display:flex;flex-direction:column;gap:8px;
  align-items:center;width:max-content;max-width:calc(100vw - 32px)}
.toast{display:flex;gap:14px;align-items:center;padding:10px 16px;border-radius:10px;background:var(--fg);color:var(--bg);
  box-shadow:0 4px 18px rgba(0,0,0,.25);font-size:14px}
.toast.err{background:#c0392b;color:#fff}
.toast button{margin:0;padding:2px 10px;background:transparent;color:inherit;border:1px solid currentColor;font-size:13px}
`;

/**
 * /dev/decisions 的正文。
 * @param {Array<object>} rows listDecisions 的结果
 * @param {string} stage 当前栏
 * @param {{sig?: string, script?: string}} [opts] sig = decisionsSig；script = 客户端脚本 URL（带版本）
 */
export function renderDecisions(rows, stage, { sig = '', script = '', conflict = false } = {}) {
  const counts = Object.fromEntries(DECISION_STAGES.map(([k]) => [k, rows.filter((r) => inDecisionStage(r, k)).length]));
  const tabs = DECISION_STAGES.map(([k, label]) => `<a href="/dev/decisions?stage=${k}" data-stage="${k}"${
    k === stage ? ' class="on"' : ''}>${esc(label)} <span class="n">${counts[k]}</span></a>`).join('');
  const shown = rows.filter((r) => inDecisionStage(r, stage)).length;
  const empty = stage === 'todo' ? '没有待拍的了。' : '这一栏是空的。';
  return `<div class="dtop"><h1>拍板台</h1><span id="dsync" class="muted"></span></div>
<p class="muted">Claude 把要你拍板的 PR 取舍、反馈建议、issue、审查发现写在这里。点一个决定即可，想补充就先在框里写再点；点「没看懂」后 Claude 会回一条解释、点「要设计图」后 Claude 会画设计图附上来，这条都回到待拍。Claude 执行途中要问你的，会作为一条新的待拍事项（标「阻塞着」原事项）出现；原事项进「等待中」，你答完、Claude 结掉那条后自动回到待执行。点完不刷新页面，可以撤销。</p>
<details class="legend muted"><summary>决定含义与快捷键</summary>
<div><span><b>做 / 方案</b> 照建议做</span><span><b>不做</b> 这次不做、关单</span><span><b>以后</b> 先挂着</span><span><b>永远不做</b> 拉黑，以后不再提</span><span><b>没看懂</b> 让 Claude 再解释</span><span><b>要设计图</b> 交互想象不出来，让 Claude 画设计图再拍</span><span><b>你定</b> 按 Claude 的判断做</span></div>
<div><span><kbd>J</kbd><kbd>K</kbd>下一条 / 上一条</span><span><kbd>1</kbd>…<kbd>6</kbd>做 / 选方案</span><span><kbd>X</kbd>不做</span><span><kbd>L</kbd>以后</span><span><kbd>N</kbd>永远不做</span><span><kbd>E</kbd>没看懂</span><span><kbd>D</kbd>要设计图</span><span><kbd>Y</kbd>你定</span><span><kbd>C</kbd>写留言</span><span><kbd>U</kbd>撤销决定</span><span><kbd>Ctrl</kbd>+<kbd>Enter</kbd>只发留言</span><span><kbd>Esc</kbd>离开输入框</span></div>
</details>
${conflict ? '<p class="note">刚才那条在你提交前已被别人改了决定，你的决定没有提交。下面是最新状态，看过后再拍。</p>' : ''}
<nav class="tabs" id="dtabs">${tabs}</nav>
<div id="dlist" data-sig="${esc(sig)}" data-stage="${esc(stage)}">
${rows.map((r) => card(r, stage, { hidden: !inDecisionStage(r, stage) })).join('\n')}
</div>
<p id="dempty" class="muted"${shown ? ' hidden' : ''}>${esc(empty)}</p>
<div id="dtoast" role="status" aria-live="polite"></div>
${script ? `<script src="${esc(script)}" defer></script>` : ''}`;
}

export function decisionStageParam(v) {
  return DECISION_STAGES.some(([k]) => k === v) ? v : 'todo';
}
