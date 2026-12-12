// 拍板台 JSON API + 开发者个人密钥（迁移 0024）。
//
// 让没有 Cloudflare 凭据的开发者（及其本机代理）也能用 scripts/decisions.mjs：开发者在处理台 /dev/keys
// 给自己签发密钥，代理带 `Authorization: Bearer fdk_…` 调下面的接口。密钥只能读写拍板台，
// 拿不到反馈、账户等其余数据；账户被撤开发者后密钥随之失效，也可在 /dev/keys 单把吊销。
//
//   GET    /v1/decisions                          全部事项（最近 listMax 条，含留言与 stage）
//   GET    /v1/decisions/:id                      单条
//   POST   /v1/decisions          {items:[…]}     写入待拍事项（同 id 已存在的跳过、不覆盖）→ {inserted, skipped}
//   POST   /v1/decisions/:id/notes   {text}       以 Claude 身份留言（记下签发密钥的开发者）
//   POST   /v1/decisions/:id/close   {state: done|dropped, text}  结单 / 撤回（同一批里解除等着本条的父项并给它们留言）
//   POST   /v1/decisions/:id/block   {on|external|ask:{title, choices?}, text}  挂等待（迁移 0033）→ {blocked_on, child}
//   POST   /v1/decisions/:id/unblock {text}       解除等待 → {was}
//   POST   /v1/decisions/:id/verdict {v}          按开发者留言校正决定（do|skip|…|choice:<key>；与 CLI 一样记为无署名）
//   POST   /v1/decisions/:id/files?name=<文件名>   请求体 = 文件原始字节，附一个附件（≤ 10 MB，每条 ≤ 10 个）
//   GET    /v1/decisions/:id/files/:n             取第 n 个附件
//   DELETE /v1/decisions/:id/files/:n             删第 n 个附件（R2 对象一并删）
//   POST   /v1/decisions/:id/files/:n/share       给第 n 个附件签发公开链接（已有就回原来的）→ {url, path, created}；签发人记为密钥所属开发者
//   DELETE /v1/decisions/:id/files/:n/share       撤销第 n 个附件的公开链接 → {revoked}
//
// SQL 与校验全部复用 decisions.js（与网页、wrangler 模式的 CLI 同一份）。
// 鉴权只认请求头，不读 Cookie，所以没有 CSRF 面；限流与鉴权由路由表（DECISIONS_API_ROUTES）声明、worker.js 分发器执行。

import { HttpError, json, parseJsonBytes, readBodyBytes } from './util.js';
import { ANY } from './router.js';
import { isDeveloper } from './roles.js';
import { API_KEY_LIMITS, apiKeyAccount, createApiKey, listApiKeys, revokeApiKey } from './api_keys.js';
import {
  ADD_NOTE_SQL, DECISION_ID_RE, DECISION_LIMITS, DECISION_VERDICTS, INSERT_DECISION_SQL, SET_VERDICT_SQL,
  blockDecisionPlan, cleanDecisionText, closeDecisionPlan, decisionFileResponse, decisionFileType, decisionMigrationFields, decisionReader,
  decisionStage, getDecision, insertDecisionArgs, listDecisions, normalizeDecision, parseChoices, parseDecisionFiles,
  revokeDecisionFileShare, runDecisionPlan, shareDecisionFile, unblockDecisionPlan,
} from './decisions.js';

export const DECISION_KEY_PREFIX = 'fdk_';
export const DECISION_KEY_RE = /^fdk_[A-Za-z0-9_-]{43}$/;
export const DECISION_KEY_LIMITS = API_KEY_LIMITS;

/** 拍板台密钥：只给开发者，只能读写拍板台。 */
export const DECISION_KEY_KIND = Object.freeze({
  table: 'decision_api_keys',
  prefix: DECISION_KEY_PREFIX,
  re: DECISION_KEY_RE,
  roleOk: isDeveloper,
  missingCode: 'decision_key_required',
  badCode: 'bad_decision_key',
});

/** 写入事项的请求体上限：每条最长约 2 万字（UTF-8 最坏 3 字节 / 字），一批 20 条够用。 */
const ADD_BODY_MAX = 1024 * 1024;
const SMALL_BODY_MAX = 64 * 1024;

/**
 * 密钥备注的唯一清洗口径（拍板台 / 反馈两种密钥共用）：最多 labelMax 字、不能换行；空 → null。
 * @param {string} label
 * @returns {string|null}
 */
export function cleanKeyLabel(label) {
  let name;
  try {
    name = cleanDecisionText(label, API_KEY_LIMITS.labelMax, '备注');
  } catch {
    throw new HttpError(400, 'bad_label');
  }
  if (name && name.includes('\n')) throw new HttpError(400, 'bad_label');
  return name || null;
}

/**
 * 本账户的全部拍板台密钥（含已吊销），新的在前。不含哈希。
 * @param {object} env
 * @param {string} accountId
 */
export function listDecisionKeys(env, accountId) {
  return listApiKeys(env, DECISION_KEY_KIND, accountId);
}

/**
 * 签发一把拍板台密钥；明文只在返回值里出现这一次。
 * @param {object} env
 * @param {{id: string}} dev
 * @param {string} label
 * @param {number} now
 * @returns {Promise<{id: string, token: string}>}
 */
export function createDecisionKey(env, dev, label, now) {
  return createApiKey(env, DECISION_KEY_KIND, dev, cleanKeyLabel(label), now);
}

/**
 * 吊销本人的一把拍板台密钥（别人的或不存在的 → 404；已吊销的幂等）。
 * @param {object} env
 * @param {{id: string}} dev
 * @param {string} keyId
 * @param {number} now
 */
export function revokeDecisionKey(env, dev, keyId, now) {
  return revokeApiKey(env, DECISION_KEY_KIND, dev, keyId, now);
}

/**
 * Bearer 密钥 → 开发者账户。缺 / 格式不对 → 401 decision_key_required；
 * 不存在、已吊销、账户已不是开发者 → 401 bad_decision_key（不区分，免得探测）。
 * @param {object} env
 * @param {Request} request
 * @param {number} now
 * @returns {Promise<{id: string, nickname: string, role: string, key_id: string}>}
 */
export function decisionKeyAccount(env, request, now) {
  return apiKeyAccount(env, DECISION_KEY_KIND, request, now);
}


/**
 * 个人密钥能拿到的事项字段白名单。listDecisions / getDecision 是网页与 wrangler CLI 共用的完整行，
 * 联表带着关联反馈的标题 / 正文 / 附件（feedback_*）和拍板人账户 id（verdict_by）；密钥的约定是
 * 碰不到反馈和账户数据，所以这里按白名单逐字段挑，新加的列不在名单里就不出去。
 * verdict_nick / 留言 nick 是拍板台上本来就展示的开发者署名，claude_at / blocked_on 是 CLI 算 stage 要用的；
 * blocked_title / blocking 是拍板台内部的事项标题（所等子事项、仍在等本条的父项）。
 */
const API_ITEM_FIELDS = Object.freeze([
  'id', 'kind', 'title', 'ask', 'pros', 'cons', 'choices', 'source', 'original', 'rec', 'state', 'resolution',
  'verdict', 'choice', 'verdict_at', 'verdict_nick', 'claude_at', 'files', 'created_at', 'updated_at',
  'blocked_on', 'blocked_at', 'blocked_note', 'blocked_title', 'blocking',
]);
const API_NOTE_FIELDS = Object.freeze(['id', 'author', 'nick', 'body', 'created_at']);

/**
 * @param {Record<string, unknown>} row
 * @param {readonly string[]} fields
 * @returns {Record<string, unknown>}
 */
function pick(row, fields) {
  /** @type {Record<string, unknown>} */
  const out = {};
  for (const k of fields) out[k] = row[k] ?? null;
  return out;
}

/**
 * 完整行 → 个人密钥的响应形状（白名单字段 + stage + 白名单留言）。
 * @param {Record<string, any>} row
 * @returns {Record<string, unknown>}
 */
export function apiDecision(row) {
  return {
    ...pick(row, API_ITEM_FIELDS),
    stage: decisionStage(row),
    notes: (row.notes || []).map((n) => pick(n, API_NOTE_FIELDS)),
  };
}

async function readJson(request, max) {
  const bytes = await readBodyBytes(request, max);
  const body = bytes.length ? parseJsonBytes(bytes) : {};
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw new HttpError(400, 'bad_json');
  return body;
}

/** 校验失败（normalizeDecision / cleanDecisionText 抛的 Error）→ 400，带原因。 */
function invalid(fn) {
  try {
    return fn();
  } catch (e) {
    if (e instanceof HttpError) throw e;
    throw new HttpError(400, 'invalid', e.message);
  }
}

async function existing(env, id) {
  if (!DECISION_ID_RE.test(id)) throw new HttpError(404, 'not_found');
  const row = await env.DB.prepare('SELECT id, state, choices, files FROM decisions WHERE id = ?1').bind(id).first();
  if (!row) throw new HttpError(404, 'not_found');
  return row;
}

/**
 * 写入一批事项。先全部校验，任一不合法整批不写。迁移字段（verdict / notes）只给 wrangler 模式的 CLI 用，这里拒收，
 * 免得静默丢掉。
 * @returns {Promise<{inserted: string[], skipped: string[]}>}
 */
export async function addDecisions(env, list, now) {
  if (!Array.isArray(list) || !list.length) throw new HttpError(400, 'invalid', 'items 必须是非空数组');
  const rows = invalid(() => {
    const seen = new Set();
    return list.map((raw) => {
      const m = decisionMigrationFields(raw);
      if (m.verdict !== null || m.notes.length) {
        throw new Error('verdict / notes 是迁移字段，只能用 wrangler 模式写入');
      }
      const d = normalizeDecision(raw);
      if (seen.has(d.id)) throw new Error(`本批 id 重复：${d.id}`);
      seen.add(d.id);
      return d;
    });
  });
  const res = await env.DB.batch(rows.map((d) => env.DB.prepare(INSERT_DECISION_SQL).bind(...insertDecisionArgs(d, now))));
  const inserted = [];
  const skipped = [];
  rows.forEach((d, i) => ((res[i] && res[i].meta && res[i].meta.changes === 1) ? inserted : skipped).push(d.id));
  return { inserted, skipped };
}

/**
 * @param {string} v do|skip|…|choice:<key>
 * @param {string|null} choicesRaw
 * @returns {{verdict: string, choice: string|null}}
 */
function parseVerdict(v, choicesRaw) {
  let verdict = typeof v === 'string' ? v : '';
  let choice = null;
  if (verdict.startsWith('choice:')) {
    choice = verdict.slice(7);
    verdict = 'choice';
    if (!parseChoices(choicesRaw).some((c) => c.key === choice)) throw new HttpError(400, 'bad_choice');
  } else if (!(verdict in DECISION_VERDICTS) || verdict === 'choice') {
    throw new HttpError(400, 'bad_verdict');
  }
  return { verdict, choice };
}

function nonce() {
  return [...crypto.getRandomValues(new Uint8Array(4))].map((b) => b.toString(16).padStart(2, '0')).join('');
}

/** 追加一个代理附件（不带 by，卡片上不标「开发者上传」）。与网页上传同样只收进行中的事项。 */
const APPEND_AGENT_FILE_SQL = `UPDATE decisions SET files = json_insert(COALESCE(files, '[]'), '$[#]', json(?2)), updated_at = ?3
  WHERE id = ?1 AND state = 'open' AND json_array_length(COALESCE(files, '[]')) < ?4`;

/**
 * 执行挂 / 解等待的写计划；关键那条没改到行（读完之后别人抢先改了）→ 409 block_conflict。
 * batch 是一个事务，其余语句都带同样的条件，不命中时一并不生效。
 * @param {object} env
 * @param {import('./decisions.js').DecisionWritePlan} r
 */
async function checkedRun(env, r) {
  const res = await runDecisionPlan(env, r.plan);
  const hit = res[r.check];
  if (!hit || !hit.meta || hit.meta.changes !== 1) throw new HttpError(409, 'block_conflict', '这条刚被别人改了，重读后再试');
}

/** 删附件的乐观锁：files 列仍是读到的那一份才写，并发改动 → 409。 */
const REPLACE_FILES_SQL = 'UPDATE decisions SET files = ?2, updated_at = ?3 WHERE id = ?1 AND files = ?4';

/**
 * /v1/decisions/** 的路由挂载点：整棵子树同一组属性（读限流、拍板台密钥、不缓存），分发器在调到这里
 * 之前已验过密钥（c.account 就是密钥所属的开发者）。
 * @type {ReadonlyArray<import('./router.js').Route>}
 */
export const DECISIONS_API_ROUTES = Object.freeze([
  {
    method: ANY, path: /^\/v1\/decisions(\/.*)?$/, limiter: 'read', cache: 'none', auth: 'decisionKey',
    doc: '拍板台 JSON API（本文件头）', handler: (c) => routeDecisionsApi(c.request, c.env, c.url, c.now, c.account),
  },
]);

/**
 * @param {Request} request
 * @param {object} env
 * @param {URL} url
 * @param {number} now
 * @param {{id: string}} dev 密钥所属的开发者
 * @returns {Promise<Response>}
 */
async function routeDecisionsApi(request, env, url, now, dev) {
  const path = url.pathname;
  const method = request.method;
  const noStore = { 'Cache-Control': 'private, no-store' };
  let m;

  if (path === '/v1/decisions') {
    if (method === 'GET') return json({ items: (await listDecisions(env)).map(apiDecision) }, 200, noStore);
    if (method === 'POST') {
      const body = await readJson(request, ADD_BODY_MAX);
      return json(await addDecisions(env, body.items, now), 200, noStore);
    }
    throw new HttpError(405, 'method_not_allowed');
  }
  if ((m = /^\/v1\/decisions\/([A-Za-z0-9_-]{1,40})$/.exec(path)) && method === 'GET') {
    return json({ item: apiDecision(await getDecision(env, m[1])) }, 200, noStore);
  }
  if ((m = /^\/v1\/decisions\/([A-Za-z0-9_-]{1,40})\/notes$/.exec(path)) && method === 'POST') {
    const body = await readJson(request, SMALL_BODY_MAX);
    const text = invalid(() => cleanDecisionText(body.text));
    if (!text) throw new HttpError(400, 'invalid', '留言不能为空');
    await existing(env, m[1]);
    await env.DB.prepare(ADD_NOTE_SQL).bind(m[1], 'claude', dev.id, text, now).run();
    return json({ ok: true }, 200, noStore);
  }
  if ((m = /^\/v1\/decisions\/([A-Za-z0-9_-]{1,40})\/close$/.exec(path)) && method === 'POST') {
    const body = await readJson(request, SMALL_BODY_MAX);
    const plan = closeDecisionPlan(m[1], body.state, body.text, now, dev.id);
    await existing(env, m[1]);
    await runDecisionPlan(env, plan);
    return json({ ok: true }, 200, noStore);
  }
  if ((m = /^\/v1\/decisions\/([A-Za-z0-9_-]{1,40})\/block$/.exec(path)) && method === 'POST') {
    const body = await readJson(request, SMALL_BODY_MAX);
    const target = { on: body.on, external: body.external, ask: body.ask };
    const r = await blockDecisionPlan(decisionReader(env), m[1], target, body.text, now, dev.id);
    await checkedRun(env, r);
    return json({ ok: true, blocked_on: r.blockedOn, child: r.child }, 200, noStore);
  }
  if ((m = /^\/v1\/decisions\/([A-Za-z0-9_-]{1,40})\/unblock$/.exec(path)) && method === 'POST') {
    const body = await readJson(request, SMALL_BODY_MAX);
    const r = await unblockDecisionPlan(decisionReader(env), m[1], body.text, now, dev.id);
    await checkedRun(env, r);
    return json({ ok: true, was: r.was }, 200, noStore);
  }
  if ((m = /^\/v1\/decisions\/([A-Za-z0-9_-]{1,40})\/verdict$/.exec(path)) && method === 'POST') {
    const body = await readJson(request, SMALL_BODY_MAX);
    const row = await existing(env, m[1]);
    if (row.state !== 'open') throw new HttpError(409, 'decision_closed');
    const { verdict, choice } = parseVerdict(body.v, row.choices);
    await env.DB.prepare(SET_VERDICT_SQL).bind(m[1], verdict, choice, null, now, now).run();
    return json({ ok: true }, 200, noStore);
  }
  if ((m = /^\/v1\/decisions\/([A-Za-z0-9_-]{1,40})\/files$/.exec(path)) && method === 'POST') {
    const name = url.searchParams.get('name') || '';
    const type = decisionFileType(name);
    if (!type || name.includes('/') || name.includes('\\')) throw new HttpError(400, 'bad_file_type');
    if (name.length > DECISION_LIMITS.fileNameMax) throw new HttpError(400, 'bad_file_name');
    const row = await existing(env, m[1]);
    if (row.state !== 'open') throw new HttpError(409, 'decision_closed');
    if (parseDecisionFiles(row.files, m[1]).length >= DECISION_LIMITS.filesMax) throw new HttpError(400, 'too_many_files');
    const bytes = await readBodyBytes(request, DECISION_LIMITS.fileMax);
    if (!bytes.length) throw new HttpError(400, 'no_file');
    const key = `decisions/${m[1]}/${nonce()}-${name.replace(/[^A-Za-z0-9._-]+/g, '_')}`;
    await env.MEDIA.put(key, bytes, { httpMetadata: { contentType: type.type } });
    const entry = { name, type: type.type, key, bytes: bytes.length };
    const r = await env.DB.prepare(APPEND_AGENT_FILE_SQL).bind(m[1], JSON.stringify(entry), now, DECISION_LIMITS.filesMax).run();
    if (!r.meta || r.meta.changes !== 1) {
      await env.MEDIA.delete(key);
      throw new HttpError(409, 'files_changed');
    }
    return json({ ok: true, file: entry }, 200, noStore);
  }
  if ((m = /^\/v1\/decisions\/([A-Za-z0-9_-]{1,40})\/files\/(\d{1,2})\/share$/.exec(path))) {
    if (method === 'POST') {
      const { path: p, created } = await shareDecisionFile(env, dev, m[1], Number(m[2]), now);
      return json({ ok: true, url: url.origin + p, path: p, created }, 200, noStore);
    }
    if (method === 'DELETE') return json({ ok: true, ...(await revokeDecisionFileShare(env, m[1], Number(m[2]), now)) }, 200, noStore);
    throw new HttpError(405, 'method_not_allowed');
  }
  if ((m = /^\/v1\/decisions\/([A-Za-z0-9_-]{1,40})\/files\/(\d{1,2})$/.exec(path))) {
    if (method === 'GET') return decisionFileResponse(env, m[1], Number(m[2]));
    if (method === 'DELETE') {
      const row = await existing(env, m[1]);
      const list = parseDecisionFiles(row.files, m[1]);
      const n = Number(m[2]);
      if (!list[n]) throw new HttpError(404, 'not_found');
      const [gone] = list.splice(n, 1);
      const r = await env.DB.prepare(REPLACE_FILES_SQL).bind(m[1], JSON.stringify(list), now, row.files).run();
      if (!r.meta || r.meta.changes !== 1) throw new HttpError(409, 'files_changed');
      await env.MEDIA.delete(gone.key);
      return json({ ok: true, removed: gone.name }, 200, noStore);
    }
  }
  throw new HttpError(404, 'not_found');
}
