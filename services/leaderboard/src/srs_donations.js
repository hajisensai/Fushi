// SRS 复习历史捐赠（给 anki-rwkv 训练调度模型；设计 docs/specs/2026-11-26-srs-review-donation.md，迁移 0027 / 0029 / 0033）。
//
// 文件格式（迁移 0033，2026-12）：新客户端交 Anki 研究数据集 `.revlog`（`anki.stats.Dataset` 的 protobuf 字节，同 Anki
// `Collection::export_dataset`；只有复习记录与卡片 / 牌组 id，不含任何卡面内容），上传带 `x-donation-format: revlog`；
// 不带这个头的是旧客户端的 `.apkg`（zip，可能带词头 / 读音），过渡期照收。行里记 format，R2 键按格式分扩展名，
// 同一 donorId 换格式重传时成功后删掉旧格式的对象（旧的带单词的 .apkg 被新文件替换掉）。
//
// 附加文件（迁移 0034）：`.revlog` 保持纯标准 Dataset，它放不下的数字（逐条 revlog 的来源 / 翻面前用时，整份的 UTC 偏移、
// 换日时刻、app 版本）由客户端另传一个 gzip 压缩的 JSON，存为同一 donorId 的第二个对象
// `srs-donations/<donorId>.extras.json.gz`。它逐条按 revlog id 对齐当时那份 .revlog，所以上传时必须带那份 .revlog 的
// updatedAt（`x-donation-revlog-updated-at`）；.revlog 重传时旧附加文件删掉（等客户端补传新的）。附加文件是可选的：
// 旧客户端没有它，.revlog 照常；它上传失败不影响 .revlog（客户端下次补传）。
//
// 身份：客户端由 profileUid 派生 donorId（32 位小写 hex）与 donorKey（64 位 hex，Bearer 凭据）。
// 服务端只存 key_hash = hex(sha256(donorKey 的小写形式按 UTF-8))；第一次上传的 key 认领该 donorId，
// 之后同一 donorId 的上传 / 查询 / 撤回都必须带同一把 key，否则 403 donor_key_mismatch。
//
// 接口：
//   PUT    /v1/srs-donations/:donorId   [Bearer donorKey] body = 捐赠文件原始字节（application/octet-stream，流式写 R2）
//          头 Content-Length（必须，≤ 64 MiB）、x-donation-format（可选：`revlog`；不带 = `apkg`，其他值 400 bad_format）、
//          x-donation-reviews / x-donation-cards（非负整数）、x-donation-app-version（可选，≤ 64 个 [A-Za-z0-9.+_-]）。
//          魔数：apkg 必须是 zip（PK\x03\x04，否则 415 not_a_zip）；revlog 首字节必须是 Dataset 某个字段的 tag
//          （0x0a / 0x12 / 0x1a / 0x20，否则 415 not_a_revlog）。
//          → 200 {donated: true, reviews, cards, updatedAt, format}（与 GET 同一形状，donationStatus）。同一 donorId 重传覆盖
//          R2 `srs-donations/<donorId>.<format>`（格式变了的，成功后删掉旧格式的对象）。
//          限流：每 donorId 每小时 2 次（429 rate_limited）；每 IP 每 UTC 日 128 MiB（429 upload_quota_daily，
//          按声明长度计，传失败不退）；全局扣 media 日预算 1 次 + write_rows；字节占 budget.js 的捐赠专用池
//          （'donation'，media_usage.donation_bytes，DONATION_QUOTA_BYTES 默认 2 GiB，满了 507 donation_quota；
//          捐赠包永不过期，所以不与 30 天过期的反馈视频共池）。重传只预占比旧文件多出的字节，成功后归还
//          变小的差额；撤回归还整份。曾撤回的，删掉那条撤回记录（新文件在 feed 里取代它）。
//          .revlog 重传时同一 donorId 的旧附加文件一并删掉（它对齐的是旧 .revlog）。
//   PUT    /v1/srs-donations/:donorId/extras   [Bearer donorKey] body = 附加文件（gzip，魔数 1f 8b，否则 415 not_gzip）
//          头 Content-Length（必须，≤ 16 MiB）、x-donation-revlog-updated-at（必须：它对齐的那份 .revlog 的 updatedAt）。
//          这一 donorId 没有 .revlog 捐赠 409 no_revlog；updatedAt 对不上（.revlog 已被重传 / 撤回）409 revlog_changed。
//          → 200 状态（同 GET）。限流：每 donorId 每小时 4 次；IP 日额度与配额池同 .revlog。
//   PUT    /v1/srs-donations/:donorId/content   [Bearer donorKey] body = age 密文（`age-encryption.org/v1`，卡片的词 + 查词事件，
//          客户端在本机加密、服务端解不开；设计 docs/specs/2026-12-11-srs-rwkv-content-lookup.md「C」，迁移 0035）。
//          魔数不符 415 not_age；头 / 409 语义 / IP 日额度 / 配额池同 extras（上限 64 MiB，每 donorId 每小时 4 次）。
//          另须带 `x-donation-content-gen`（状态响应里的 contentGen：这次上传依据的那次同意；缺了 400 bad_content_gen）；
//          期间用户关掉了「词与查词数据」（DELETE …/content 让代号 +1）时 409 content_revoked，刚写的对象删掉。
//          存 R2 `srs-donations/<donorId>.<obj>.content.age`（每次上传一个新对象，迁移 0036）；**不进 anki-rwkv feed**
//          （清单 / 下载路径都不认它），只给 Fushi 自用（管理端拉取）；.revlog 重传 / 撤回时一并删。
//   DELETE /v1/srs-donations/:donorId/content   [Bearer donorKey] 只删内容文件（用户在捐赠页关掉「词与查词数据」时立即调）：
//          撤回代号 +1（在途的内容上传随之作废）、清 content_* 列、删 R2 对象、字节还给捐赠池，.revlog 与附加文件不动
//          → 200 状态（同 GET，不再带 content*，contentGen 是新代号）；
//          幂等（没有内容文件 / 没有捐赠记录也 200，后者回 {donated: false}）。管理端内容清单随即不再列它。
//   GET    /v1/srs-donations/:donorId   [Bearer donorKey] → 200 {donated, reviews, cards, updatedAt, format, contentGen,
//          extrasBytes?, extrasUpdatedAt?, contentBytes?, contentUpdatedAt?}（有才带）；无记录 {donated: false}
//          （app 见 format = 'apkg' 时提示一次「已改成不含内容的新格式」并可一键重传；format = 'revlog' 而没有
//          extrasUpdatedAt 时补传附加文件）
//   DELETE /v1/srs-donations/:donorId   [Bearer donorKey] → 删 R2（含附加文件）+ 行、写撤回记录 → 200 {donated: false}；
//          无记录也 200（不写撤回）
//   GET    /v1/srs-donations/stats      公开、无需鉴权 → 200 {donors, reviews}（捐赠者数 / 复习条数合计，无记录各为 0）；
//          其他方法 405。「捐赠者到 30 人提醒所有者」由所有者本地的 kaguya bot 轮询此接口完成，服务端不发通知。
//
// 管理（HTTP Basic，ADMIN_USER / ADMIN_PASS，admin.js checkBasicAuth）：
//   POST   /v1/admin/srs-donations/feeds      body {label} → 签发长期 feed 凭据（随机 32 字节 token，库里只存 sha256）
//          → 200 {id, label, createdAt, url, token}（token 明文只给这一次）。CLI：node scripts/srs_donation_feed.mjs create <label>
//   DELETE /v1/admin/srs-donations/feeds/:id  吊销（幂等）→ 200 {id, revokedAt}；不存在 404
//   GET    /v1/admin/srs-donations/content   → {format: 'fushi-srs-donation-content', version: 1, files:[{donorId, bytes, updatedAt,
//                                               revlogUpdatedAt, etag, path, revlog: {bytes, updatedAt, etag, path},
//                                               extras: {bytes, updatedAt, etag, path} | null}], withdrawn:[{donorId, withdrawnAt}]}
//   GET    /v1/admin/srs-donations/content/:donorId  → 一份内容密文（attachment，ETag，If-None-Match 命中 304；没有 404）。
//   GET    /v1/admin/srs-donations/content/:donorId/revlog | /extras → 它对齐的 .revlog / 附加文件（同上；只给有内容密文的）。
//                                               拉取脚本 scripts/srs_content_pull.mjs。
//   GET    /v1/admin/srs-donations            → 统计 {donors, reviews, cards, bytes, formats: {apkg, revlog},
//                                               pool: {usedBytes, quotaBytes}, withdrawals, feeds:[{id, label, createdAt, revokedAt}]}
//
// feed 下载（链接里的 token 即凭据，无其他认证；长期有效，吊销后 404；清单实时，不是快照）：
//   GET /d/srs-donations/<token>/                 JSON 清单 {format: 'fushi-srs-donation-feed', version: 1,
//                                                 files:[{donorId, format, reviews, cards, bytes, updatedAt, etag, url,
//                                                 extrasUrl?, extrasBytes?, extrasEtag?}]（有附加文件才带 extras*），
//                                                 withdrawn:[{donorId, withdrawnAt}], withdrawnUrl}；带 ETag，
//                                                 If-None-Match 命中 304（定时轮询什么都没变时不传体）
//   GET /d/srs-donations/<token>/<donorId>.<format>  attachment / application/octet-stream，ETag = 清单里的 etag
//                                                 （If-None-Match 命中 304）；已撤回 / 不存在 / 扩展名与这份捐赠的格式
//                                                 不符 → 404。清单里的 url 已带对的扩展名（`format` 字段同值）。
//   GET /d/srs-donations/<token>/<donorId>.extras.json.gz  附加文件（同上的 attachment / ETag 规则；没有 → 404）
//   GET /d/srs-donations/<token>/withdrawn.txt    全部撤回 ID，一行一个（带 ETag）
//
// 已知取舍：同一 donorId 两把不同 key 并发「首次上传」时，后到的那次在写行时才发现冲突（409 conflict），
// 但 R2 对象已被它覆盖；donorId 由 profileUid 派生，能撞上的人本就能拿到 donorKey，按 spec 接受。

import { HttpError, hex, json, sha256 } from './util.js';
import { bearerToken } from './credentials.js';
import { DAY, HOUR, hit } from './ratelimit.js';
import { deleteMedia, poolUsage, releaseMediaBytes, reserveMediaBytes, spend } from './budget.js';
import { ANY } from './router.js';

export const SRS_DONATION_PATH = '/v1/srs-donations/';
export const SRS_DONATION_ADMIN_PATH = '/v1/admin/srs-donations';
export const SRS_DONATION_DOWNLOAD_PATH = '/d/srs-donations/';

export const SRS_DONATION_LIMITS = {
  /** 单个捐赠包上限 64 MiB（10 万条复习的脱敏包约几 MB）。 */
  maxBytes: 64 * 1024 * 1024,
  uploadsPerDonorHour: 2,
  /** 每 IP 每 UTC 日上传字节（两次满额）。 */
  bytesPerIpDay: 128 * 1024 * 1024,
  maxCount: 1e9,
  /** 附加文件上限 16 MiB（gzip 后几十万条 revlog 约 1–3 MB）。 */
  maxExtrasBytes: 16 * 1024 * 1024,
  extrasUploadsPerDonorHour: 4,
  /** 内容文件（age 密文：卡片的词 + 查词事件）上限 64 MiB。 */
  maxContentBytes: 64 * 1024 * 1024,
  contentUploadsPerDonorHour: 4,
};

/** 一次上传的估算写入行数（捐赠行 + 撤回清理 + 限流 / 预算计数）。 */
const UPLOAD_WRITE_ROWS = 8;
const DELETE_WRITE_ROWS = 4;
const POOL = 'donation';
const ZIP_MAGIC = [0x50, 0x4b, 0x03, 0x04];
/** `anki.stats.Dataset` 的字段 tag：revlogs / cards / decks（长度定界）、next_day_at（varint）。 */
const REVLOG_FIRST_BYTES = new Set([0x0a, 0x12, 0x1a, 0x20]);
const GZIP_MAGIC = [0x1f, 0x8b];
/** age 密文头：`age-encryption.org/v1`（age 后量子混合收件人 age1pq1，ML-KEM-768 + X25519；客户端在 Rust 内核里加密）。 */
const AGE_MAGIC = Array.from(new TextEncoder().encode('age-encryption.org/v1'));
/** 附加文件的扩展名（R2 键与 feed 下载名）。 */
export const EXTRAS_SUFFIX = 'extras.json.gz';
/** 内容文件的扩展名（R2 键与管理端下载名；不进 feed）。 */
export const CONTENT_SUFFIX = 'content.age';

/** 捐赠文件格式：新的研究数据集 / 旧的集合包（过渡期照收）。 */
export const DONATION_FORMATS = Object.freeze({ revlog: 'revlog', apkg: 'apkg' });

export const DONOR_ID_RE = /^[0-9a-f]{32}$/;
const DONOR_KEY_RE = /^[0-9a-fA-F]{64}$/;
const FEED_TOKEN_RE = /^[0-9a-f]{64}$/;
/** feed 标签（发给了谁）：1–64 个可见字符。 */
const FEED_LABEL_RE = /^[^\u0000-\u001f\u007f]{1,64}$/;
const APP_VERSION_RE = /^[A-Za-z0-9.+_-]{1,64}$/;

const NO_STORE = { 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff', 'Referrer-Policy': 'no-referrer' };

/**
 * R2 键（扩展名 = 格式）。
 * @param {string} donorId
 * @param {string} [format] 'revlog' | 'apkg'（缺省 'apkg'：迁移 0033 前的存量行）
 * @returns {string}
 */
export function donationKey(donorId, format = DONATION_FORMATS.apkg) {
  return `srs-donations/${donorId}.${format}`;
}

/**
 * 侧文件的 R2 键：每次上传一个对象，名字里带它的随机名 [obj]（迁移 0036）；[obj] 为 null = 迁移前的旧键（每个 donorId 一个）。
 * @param {string} donorId
 * @param {string} suffix
 * @param {string | null} obj
 * @returns {string}
 */
function sideKey(donorId, suffix, obj) {
  return obj ? `srs-donations/${donorId}.${obj}.${suffix}` : `srs-donations/${donorId}.${suffix}`;
}

/**
 * 附加文件的 R2 键（同一 donorId 的第二个对象）。
 * @param {string} donorId
 * @param {string | null} [obj] 行的 extras_obj
 * @returns {string}
 */
export function extrasKey(donorId, obj = null) {
  return sideKey(donorId, EXTRAS_SUFFIX, obj);
}

/**
 * 内容文件的 R2 键（同一 donorId 的第三个对象；只有 age 密文，不进 feed）。
 * @param {string} donorId
 * @param {string | null} [obj] 行的 content_obj
 * @returns {string}
 */
export function contentKey(donorId, obj = null) {
  return sideKey(donorId, CONTENT_SUFFIX, obj);
}

/** 一次侧文件上传的对象名：16 位随机 hex（与并发上传、撤回前的对象都不同名）。 */
function newSideObject() {
  const b = new Uint8Array(8);
  crypto.getRandomValues(b);
  return hex(b);
}

/**
 * 对齐 .revlog 的「侧文件」：和 .revlog 同一 donorId 的另一个 R2 对象，逐条按 .revlog 里的 id 对齐，所以上传必须带当时那份
 * .revlog 的 updatedAt；.revlog 重传 / 撤回时删掉。附加文件与内容文件共用同一条上传路径（putSideFile），差别只在这张表。
 * `objCol`：当前对象的随机名（[sideObjectKey]）；`genCol`：撤回代号（只有内容文件有：用户能单独撤回它）。
 */
const SIDE_FILES = Object.freeze({
  extras: {
    key: extrasKey, bytesCol: 'extras_bytes', atCol: 'extras_updated_at', objCol: 'extras_obj', genCol: null,
    magic: GZIP_MAGIC, badMagic: 'not_gzip',
    maxBytes: SRS_DONATION_LIMITS.maxExtrasBytes, perHour: SRS_DONATION_LIMITS.extrasUploadsPerDonorHour,
    limitKey: 'srsdonx', contentType: 'application/gzip',
  },
  content: {
    key: contentKey, bytesCol: 'content_bytes', atCol: 'content_updated_at', objCol: 'content_obj', genCol: 'content_gen',
    magic: AGE_MAGIC, badMagic: 'not_age',
    maxBytes: SRS_DONATION_LIMITS.maxContentBytes, perHour: SRS_DONATION_LIMITS.contentUploadsPerDonorHour,
    limitKey: 'srsdonc', contentType: 'application/octet-stream',
  },
});

/** 行里有没有这个侧文件。 */
function hasSide(row, side) {
  return row[side.bytesCol] !== null && row[side.bytesCol] !== undefined;
}

/** 行上这个侧文件当前对象的 R2 键。 */
function sideObjectKey(row, side) {
  return side.key(row.donor_id, row[side.objCol] ?? null);
}

/** 删掉行上这个侧文件的当前对象，按行记的字节数还给捐赠池（行记的就是当初占的；对象键唯一，不会删到别人的）。 */
async function dropSideObject(env, row, side) {
  if (!row || !hasSide(row, side)) return;
  await env.MEDIA.delete(sideObjectKey(row, side));
  await releaseMediaBytes(env, row[side.bytesCol] || 0, POOL);
}

/**
 * 在同一个事务里先读出侧文件列、再执行 [statements]（D1 batch 是一个事务）：读到的就是这几条语句清掉 / 取代的那些对象，
 * 与在途的侧文件提交不会交错（之后再提交的那次按条件对不上，删它自己写的）。返回 {before: 行 | null, results}。
 */
async function replacingSides(env, donorId, statements) {
  const out = await env.DB.batch([
    env.DB.prepare(
      `SELECT donor_id, extras_bytes, extras_obj, content_bytes, content_obj FROM srs_donations WHERE donor_id = ?1`,
    ).bind(donorId),
    ...statements,
  ]);
  return { before: out[0].results[0] ?? null, results: out.slice(1) };
}

/** 上传格式（`x-donation-format`）：不带 = 旧客户端的 apkg；未知值 400 bad_format。 */
function formatHeader(request) {
  const v = (request.headers.get('x-donation-format') || '').trim().toLowerCase();
  if (v === '') return DONATION_FORMATS.apkg;
  if (v === DONATION_FORMATS.revlog || v === DONATION_FORMATS.apkg) return v;
  throw new HttpError(400, 'bad_format');
}

/** 嗅探头部字节数与判据：apkg 是 zip 魔数；revlog 是 Dataset 的第一个字段 tag。 */
function sniffOf(format) {
  return format === DONATION_FORMATS.revlog
    ? { n: 1, ok: (head) => head.length >= 1 && REVLOG_FIRST_BYTES.has(head[0]), code: 'not_a_revlog' }
    : { n: ZIP_MAGIC.length, ok: (head) => head.length >= ZIP_MAGIC.length && ZIP_MAGIC.every((b, i) => head[i] === b), code: 'not_a_zip' };
}

/**
 * donorKey → 库里存的 key_hash。
 * @param {string} donorKey 64 位 hex（大小写不敏感）
 * @returns {Promise<string>}
 */
export async function donorKeyHash(donorKey) {
  return hex(await sha256(new TextEncoder().encode(donorKey.toLowerCase())));
}

/** 取 Bearer donorKey（格式不对 401 bad_donor_key）。 */
function bearerKey(request) {
  const token = bearerToken(request);
  if (!DONOR_KEY_RE.test(token)) throw new HttpError(401, 'bad_donor_key');
  return token.toLowerCase();
}

/** 非负整数头（必须给）。 */
function countHeader(request, name, code) {
  const v = request.headers.get(name);
  if (v === null || !/^\d{1,10}$/.test(v.trim())) throw new HttpError(400, code);
  const n = Number(v.trim());
  if (n > SRS_DONATION_LIMITS.maxCount) throw new HttpError(400, code);
  return n;
}

async function readHead(reader, n) {
  const chunks = [];
  let len = 0;
  while (len < n) {
    const { done, value } = await reader.read();
    if (done) break;
    chunks.push(value);
    len += value.byteLength;
  }
  const out = new Uint8Array(len);
  let at = 0;
  for (const c of chunks) {
    out.set(c, at);
    at += c.byteLength;
  }
  return out;
}

/** 把嗅探时已读走的头部与剩余流拼回一条流。 */
function rejoin(head, reader) {
  return new ReadableStream({
    start(controller) {
      if (head.length) controller.enqueue(head);
    },
    async pull(controller) {
      const { done, value } = await reader.read();
      if (done) controller.close();
      else controller.enqueue(value);
    },
    cancel(reason) {
      return reader.cancel(reason);
    },
  });
}

async function donorRow(env, donorId) {
  return env.DB.prepare(
    `SELECT donor_id, key_hash, bytes, reviews, cards, app_version, format, created_at, updated_at, extras_bytes,
       extras_updated_at, extras_obj, content_bytes, content_updated_at, content_obj, content_gen
     FROM srs_donations WHERE donor_id = ?1`,
  ).bind(donorId).first();
}

/** 有记录时核对 key；返回行（无记录 null）。 */
async function authorizedRow(env, donorId, keyHash) {
  const row = await donorRow(env, donorId);
  if (row && row.key_hash !== keyHash) throw new HttpError(403, 'donor_key_mismatch');
  return row;
}

/**
 * PUT：流式写 R2。所有能在读体之前判的（id / key / 长度 / 计数头 / key 归属 / 每 donorId 限流）先判；
 * 魔数通过后才扣 IP 日额度、全局预算并预占配额池。R2 put 对同一键是原子替换：中途失败旧文件仍在。
 */
async function putDonation(env, request, donorId, now, ip) {
  const keyHash = await donorKeyHash(bearerKey(request));
  const format = formatHeader(request);
  const sniff = sniffOf(format);
  const declared = request.headers.get('Content-Length');
  if (declared === null || declared === '') throw new HttpError(411, 'length_required');
  const length = Number(declared);
  if (!/^\d+$/.test(declared) || length < sniff.n || length > SRS_DONATION_LIMITS.maxBytes) {
    throw new HttpError(413, 'body_too_large');
  }
  const reviews = countHeader(request, 'x-donation-reviews', 'bad_reviews');
  const cards = countHeader(request, 'x-donation-cards', 'bad_cards');
  const versionRaw = (request.headers.get('x-donation-app-version') || '').trim();
  if (versionRaw && !APP_VERSION_RE.test(versionRaw)) throw new HttpError(400, 'bad_app_version');
  const appVersion = versionRaw || null;
  if (!request.body) throw new HttpError(400, 'bad_length');

  const existing = await authorizedRow(env, donorId, keyHash);
  await hit(env, `srsdon:${donorId}`, HOUR, SRS_DONATION_LIMITS.uploadsPerDonorHour, now);

  const reader = request.body.getReader();
  // 重传时旧文件的字节已在池里：只预占多出来的部分（R2 同键 put 是原子替换，不会同时存两份；换格式时新旧两个键
  // 短暂并存，旧的在写行成功后删掉，池里始终按一份记）。
  const oldBytes = existing && existing.bytes ? existing.bytes : 0;
  const oldFormat = existing ? (existing.format || DONATION_FORMATS.apkg) : null;
  const extra = Math.max(0, length - oldBytes);
  let reserved = false;
  try {
    const head = await readHead(reader, sniff.n);
    if (!sniff.ok(head)) throw new HttpError(415, sniff.code);
    await hit(env, `srsdon:ip:${ip}`, DAY, SRS_DONATION_LIMITS.bytesPerIpDay, now, length, 'upload_quota_daily');
    await spend(env, 'media', 1, now);
    await spend(env, 'write_rows', UPLOAD_WRITE_ROWS, now);
    if (extra > 0) {
      await reserveMediaBytes(env, extra, POOL);
      reserved = true;
    }
    // eslint-disable-next-line no-undef
    const body = rejoin(head, reader).pipeThrough(new FixedLengthStream(length));
    try {
      await env.MEDIA.put(donationKey(donorId, format), body, { httpMetadata: { contentType: 'application/octet-stream' } });
    } catch {
      throw new HttpError(400, 'bad_length');
    }
    // 新文件已就位：从这里起预占的字节归它，失败路径不再归还。
    reserved = false;
    const { before, results: [res] } = await replacingSides(env, donorId, [env.DB.prepare(
      `INSERT INTO srs_donations (donor_id, key_hash, bytes, reviews, cards, app_version, format, created_at, updated_at)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?8, ?7, ?7)
       ON CONFLICT (donor_id) DO UPDATE SET bytes = excluded.bytes, reviews = excluded.reviews, cards = excluded.cards,
         app_version = excluded.app_version, format = excluded.format, updated_at = excluded.updated_at,
         extras_bytes = NULL, extras_updated_at = NULL, extras_obj = NULL,
         content_bytes = NULL, content_updated_at = NULL, content_obj = NULL
       WHERE srs_donations.key_hash = excluded.key_hash`,
    ).bind(donorId, keyHash, length, reviews, cards, appVersion, now, format)]);
    if (res.meta.changes !== 1) {
      // 并发首次上传撞上了别的 key（文件头「已知取舍」）：行归先到的那把 key，配额池可能记偏，接受。
      throw new HttpError(409, 'conflict');
    }
    if (oldBytes > length) await releaseMediaBytes(env, oldBytes - length, POOL);
    // 换了格式：旧格式的对象（如带单词的旧 .apkg）删掉。它的字节已按「一份」在池里结算过，这里不再归还。
    if (oldFormat && oldFormat !== format) await env.MEDIA.delete(donationKey(donorId, oldFormat));
    // 旧侧文件（附加文件 / 内容文件）对齐的是旧 .revlog：删掉、归还它们的字节（客户端随后补传新的）。按写行那一刻
    // 读到的删（期间提交的侧文件也在其中；之后才到的提交对不上新 updated_at，删它自己写的）。
    for (const side of Object.values(SIDE_FILES)) await dropSideObject(env, before, side);
    // 新文件在 feed 清单里取代撤回记录（消费方按 updatedAt 换新）。
    await env.DB.prepare('DELETE FROM srs_donation_withdrawals WHERE donor_id = ?1').bind(donorId).run();
    return json(donationStatus(await donorRow(env, donorId)), 200, NO_STORE);
  } catch (e) {
    await reader.cancel().catch(() => {});
    if (reserved) await releaseMediaBytes(env, extra, POOL);
    throw e;
  }
}

/**
 * PUT 侧文件（附加文件 `/extras` 的 gzip JSON、内容文件 `/content` 的 age 密文）：流式写进 R2 的一个**新对象**（[newSideObject]），
 * 再按条件提交行：对齐的 .revlog 没变（`x-donation-revlog-updated-at` = 行的 updated_at）、行上的当前对象还是开始时那个
 * （期间没有别的上传提交）、内容文件的撤回代号还是上传依据的那个（`x-donation-content-gen`，期间用户没关掉）。提交成了才删
 * 旧对象并归还它的字节；不成只删自己写的对象（名字唯一，碰不到别人的），回 409：
 * revlog_changed（.revlog 已被重传 / 撤回）、content_revoked（期间关掉了词与查词数据）、side_changed（同一文件的另一次上传先提交了）。
 * @param {'extras' | 'content'} kind
 */
async function putSideFile(env, request, donorId, now, ip, kind) {
  const side = SIDE_FILES[kind];
  const keyHash = await donorKeyHash(bearerKey(request));
  const declared = request.headers.get('Content-Length');
  if (declared === null || declared === '') throw new HttpError(411, 'length_required');
  const length = Number(declared);
  if (!/^\d+$/.test(declared) || length < side.magic.length || length > side.maxBytes) {
    throw new HttpError(413, 'body_too_large');
  }
  const forRaw = (request.headers.get('x-donation-revlog-updated-at') || '').trim();
  if (!/^\d{1,15}$/.test(forRaw)) throw new HttpError(400, 'bad_revlog_updated_at');
  const revlogUpdatedAt = Number(forRaw);
  let gen = null;
  if (side.genCol) {
    const genRaw = (request.headers.get('x-donation-content-gen') || '').trim();
    if (!/^\d{1,15}$/.test(genRaw)) throw new HttpError(400, 'bad_content_gen');
    gen = Number(genRaw);
  }
  if (!request.body) throw new HttpError(400, 'bad_length');

  const existing = await authorizedRow(env, donorId, keyHash);
  if (!existing || existing.format !== DONATION_FORMATS.revlog) throw new HttpError(409, 'no_revlog');
  if (existing.updated_at !== revlogUpdatedAt) throw new HttpError(409, 'revlog_changed');
  if (side.genCol && existing[side.genCol] !== gen) throw new HttpError(409, 'content_revoked');
  await hit(env, `${side.limitKey}:${donorId}`, HOUR, side.perHour, now);

  const reader = request.body.getReader();
  const prevObj = existing[side.objCol] ?? null;
  const obj = newSideObject();
  const objKey = side.key(donorId, obj);
  let reserved = false;
  let written = false;
  try {
    const head = await readHead(reader, side.magic.length);
    if (head.length < side.magic.length || !side.magic.every((b, i) => head[i] === b)) {
      throw new HttpError(415, side.badMagic);
    }
    await hit(env, `srsdon:ip:${ip}`, DAY, SRS_DONATION_LIMITS.bytesPerIpDay, now, length, 'upload_quota_daily');
    await spend(env, 'media', 1, now);
    await spend(env, 'write_rows', UPLOAD_WRITE_ROWS, now);
    // 新对象与旧对象在提交前同时存在：整份预占，提交后归还旧的。
    await reserveMediaBytes(env, length, POOL);
    reserved = true;
    // eslint-disable-next-line no-undef
    const body = rejoin(head, reader).pipeThrough(new FixedLengthStream(length));
    try {
      await env.MEDIA.put(objKey, body, { httpMetadata: { contentType: side.contentType } });
    } catch {
      throw new HttpError(400, 'bad_length');
    }
    written = true;
    const res = await env.DB.prepare(
      `UPDATE srs_donations SET ${side.bytesCol} = ?3, ${side.atCol} = ?4, ${side.objCol} = ?5
       WHERE donor_id = ?1 AND updated_at = ?2 AND format = 'revlog' AND ${side.objCol} IS ?6
         ${side.genCol ? `AND ${side.genCol} = ?7` : ''}`,
    ).bind(...[donorId, revlogUpdatedAt, length, now, obj, prevObj, ...(side.genCol ? [gen] : [])]).run();
    if (res.meta.changes !== 1) throw new HttpError(409, await sideConflict(env, donorId, side, revlogUpdatedAt, gen));
    written = false;
    reserved = false;
    // 提交成了：开始时的那个对象（若有）只属于已被取代的版本，删掉并归还它的字节。
    await dropSideObject(env, existing, side);
    return json(donationStatus(await donorRow(env, donorId)), 200, NO_STORE);
  } catch (e) {
    await reader.cancel().catch(() => {});
    // 写了对象却没提交成：删掉自己写的这个（名字唯一），不留孤儿。
    if (written) await env.MEDIA.delete(objKey);
    if (reserved) await releaseMediaBytes(env, length, POOL);
    throw e;
  }
}

/** 侧文件提交没对上时，此刻的行说明了原因（409 的错误码）。 */
async function sideConflict(env, donorId, side, revlogUpdatedAt, gen) {
  const row = await donorRow(env, donorId);
  if (!row || row.format !== DONATION_FORMATS.revlog || row.updated_at !== revlogUpdatedAt) return 'revlog_changed';
  if (side.genCol && row[side.genCol] !== gen) return 'content_revoked';
  return 'side_changed';
}

/** 公开统计：捐赠者数与复习条数合计（所有者的 kaguya bot 轮询）。 */
async function publicStats(env) {
  const r = await env.DB.prepare('SELECT COUNT(*) AS donors, COALESCE(SUM(reviews), 0) AS reviews FROM srs_donations').first();
  return { donors: r.donors, reviews: r.reviews };
}

/**
 * 捐赠状态响应体：PUT 成功与 GET 共用这一个形状（客户端拿任一个都能直接当「当前状态」显示）。
 * 有附加文件才带 extrasBytes / extrasUpdatedAt（客户端见 format = 'revlog' 而没有 extrasUpdatedAt 就补传）。
 * @param {{reviews: number, cards: number, updated_at: number, format?: string, extras_bytes?: number | null,
 *   extras_updated_at?: number | null, content_bytes?: number | null, content_updated_at?: number | null} | null} row
 */
function donationStatus(row) {
  if (!row) return { donated: false };
  const out = {
    donated: true,
    reviews: row.reviews,
    cards: row.cards,
    updatedAt: row.updated_at,
    format: row.format || DONATION_FORMATS.apkg,
    // 内容撤回代号：内容上传原样带回（x-donation-content-gen），期间被撤回的上传据此作废。
    contentGen: row.content_gen ?? 0,
  };
  if (row.extras_updated_at !== null && row.extras_updated_at !== undefined) {
    out.extrasBytes = row.extras_bytes;
    out.extrasUpdatedAt = row.extras_updated_at;
  }
  if (row.content_updated_at !== null && row.content_updated_at !== undefined) {
    out.contentBytes = row.content_bytes;
    out.contentUpdatedAt = row.content_updated_at;
  }
  return out;
}

async function getDonation(env, request, donorId) {
  const keyHash = await donorKeyHash(bearerKey(request));
  const row = await authorizedRow(env, donorId, keyHash);
  return json(donationStatus(row), 200, NO_STORE);
}

/**
 * DELETE 内容文件（`/content`）：用户关掉「词与查词数据」时立即删服务端上的那份，不等 .revlog 重传 / 撤回。
 * 一个事务里读出当前内容对象、把撤回代号 +1 并清掉内容列（[replacingSides]）：在途的内容上传（带的是旧代号）此后都提交不成，
 * 各自删掉自己写的对象（putSideFile）；事务读到的那个（已提交的）在这里删、字节归还。幂等：没有内容文件也让代号 +1
 * （在途的首次上传同样作废）；没有捐赠记录回 {donated: false}。
 */
async function deleteContent(env, request, donorId, now) {
  const keyHash = await donorKeyHash(bearerKey(request));
  const row = await authorizedRow(env, donorId, keyHash);
  if (!row) return json({ donated: false }, 200, NO_STORE);
  await spend(env, 'write_rows', DELETE_WRITE_ROWS, now);
  const { before } = await replacingSides(env, donorId, [
    env.DB.prepare(
      `UPDATE srs_donations SET content_gen = content_gen + 1, content_bytes = NULL, content_updated_at = NULL,
         content_obj = NULL WHERE donor_id = ?1`,
    ).bind(donorId),
  ]);
  await dropSideObject(env, before, SIDE_FILES.content);
  return json(donationStatus(await donorRow(env, donorId)), 200, NO_STORE);
}

async function deleteDonation(env, request, donorId, now) {
  const keyHash = await donorKeyHash(bearerKey(request));
  const row = await authorizedRow(env, donorId, keyHash);
  if (!row) return json({ donated: false }, 200, NO_STORE);
  await spend(env, 'write_rows', DELETE_WRITE_ROWS, now);
  await deleteMedia(env, donationKey(donorId, row.format || DONATION_FORMATS.apkg), POOL);
  // 删行与读侧文件在一个事务里：在途的侧文件提交随后对不上（行没了），删它自己写的。
  const { before } = await replacingSides(env, donorId, [
    env.DB.prepare('DELETE FROM srs_donations WHERE donor_id = ?1').bind(donorId),
    env.DB.prepare(
      `INSERT INTO srs_donation_withdrawals (donor_id, withdrawn_at) VALUES (?1, ?2)
       ON CONFLICT (donor_id) DO UPDATE SET withdrawn_at = excluded.withdrawn_at`,
    ).bind(donorId, now),
  ]);
  for (const side of Object.values(SIDE_FILES)) await dropSideObject(env, before, side);
  return json({ donated: false }, 200, NO_STORE);
}

function feedUrl(origin, token) {
  return `${origin}${SRS_DONATION_DOWNLOAD_PATH}${token}/`;
}

/** 管理请求体（JSON，≤ 4 KiB）。 */
async function adminJson(request) {
  const text = await request.text();
  if (text.length > 4096) throw new HttpError(413, 'body_too_large');
  if (!text) return {};
  try {
    const v = JSON.parse(text);
    return v && typeof v === 'object' ? v : {};
  } catch {
    throw new HttpError(400, 'bad_json');
  }
}

/**
 * 签发一个 feed 凭据：随机 32 字节 token，库里只存它的 sha256；明文只在这次响应里给。
 * @returns {Promise<{id: number, label: string, createdAt: number, url: string, token: string}>}
 */
export async function createDonationFeed(env, origin, label, now) {
  if (typeof label !== 'string' || !FEED_LABEL_RE.test(label)) throw new HttpError(400, 'bad_label');
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  const token = hex(bytes);
  const tokenHash = hex(await sha256(new TextEncoder().encode(token)));
  const row = await env.DB.prepare(
    'INSERT INTO srs_donation_feeds (label, token_hash, created_at) VALUES (?1, ?2, ?3) RETURNING id',
  ).bind(label, tokenHash, now).first();
  return { id: row.id, label, createdAt: now, url: feedUrl(origin, token), token };
}

/** 吊销 feed（幂等；不存在 404）。 */
async function revokeDonationFeed(env, id, now) {
  const row = await env.DB.prepare('SELECT id, revoked_at FROM srs_donation_feeds WHERE id = ?1').bind(id).first();
  if (!row) throw new HttpError(404, 'not_found');
  if (row.revoked_at === null) {
    await env.DB.prepare('UPDATE srs_donation_feeds SET revoked_at = ?2 WHERE id = ?1').bind(id, now).run();
    return { id, revokedAt: now };
  }
  return { id, revokedAt: row.revoked_at };
}

async function donationStats(env) {
  const s = await env.DB.prepare(
    `SELECT COUNT(*) AS donors, COALESCE(SUM(reviews), 0) AS reviews, COALESCE(SUM(cards), 0) AS cards,
       COALESCE(SUM(bytes), 0) AS bytes FROM srs_donations`,
  ).first();
  const byFormat = (await env.DB.prepare('SELECT format, COUNT(*) AS n FROM srs_donations GROUP BY format').all()).results;
  const formats = { apkg: 0, revlog: 0 };
  for (const f of byFormat) formats[f.format] = f.n;
  const w = await env.DB.prepare('SELECT COUNT(*) AS n FROM srs_donation_withdrawals').first();
  const c = await env.DB.prepare(
    'SELECT COUNT(*) AS n, COALESCE(SUM(content_bytes), 0) AS bytes FROM srs_donations WHERE content_updated_at IS NOT NULL',
  ).first();
  const feeds = (await env.DB.prepare(
    'SELECT id, label, created_at, revoked_at FROM srs_donation_feeds ORDER BY id',
  ).all()).results.map((f) => ({ id: f.id, label: f.label, createdAt: f.created_at, revokedAt: f.revoked_at }));
  const pool = await poolUsage(env, POOL);
  return { donors: s.donors, reviews: s.reviews, cards: s.cards, bytes: s.bytes, formats, pool, withdrawals: w.n, content: { donors: c.n, bytes: c.bytes }, feeds };
}

/** token → 有效（未吊销）的 feed；格式不对 / 不存在 / 已吊销一律 404（不区分，免得探测）。 */
async function liveFeed(env, token) {
  if (!FEED_TOKEN_RE.test(token)) throw new HttpError(404, 'not_found');
  const tokenHash = hex(await sha256(new TextEncoder().encode(token)));
  const f = await env.DB.prepare('SELECT id FROM srs_donation_feeds WHERE token_hash = ?1 AND revoked_at IS NULL')
    .bind(tokenHash).first();
  if (!f) throw new HttpError(404, 'not_found');
  return f;
}

/** 弱比较 If-None-Match（逗号分隔 / `*`）。 */
function etagMatches(request, etag) {
  const inm = request.headers.get('If-None-Match');
  if (!inm) return false;
  return inm.split(',').some((t) => {
    const v = t.trim().replace(/^W\//, '');
    return v === '*' || v === etag;
  });
}

const FEED_HEADERS = { 'X-Robots-Tag': 'noindex, nofollow', ...NO_STORE };

/** 带 ETag 的文本响应；If-None-Match 命中回 304。ETag = sha256(body) 前 32 位。 */
async function conditionalText(request, text, contentType) {
  const etag = `"${hex(await sha256(new TextEncoder().encode(text))).slice(0, 32)}"`;
  if (etagMatches(request, etag)) return new Response(null, { status: 304, headers: { ETag: etag, ...FEED_HEADERS } });
  return new Response(text, { headers: { 'Content-Type': contentType, ETag: etag, ...FEED_HEADERS } });
}

/** 文件 ETag：由捐赠行的 updated_at 与大小决定（每次重传 updated_at 都变），304 不必读 R2。 */
function fileEtag(d) {
  return `"${d.updated_at}-${d.bytes}"`;
}

/** 附加文件 ETag：同理由 extras_updated_at 与大小决定。 */
function extrasEtag(d) {
  return `"x${d.extras_updated_at}-${d.extras_bytes}"`;
}

/** 内容文件 ETag：由 content_updated_at 与大小决定。 */
function contentEtag(d) {
  return `"c${d.content_updated_at}-${d.content_bytes}"`;
}

/** 下载响应（attachment）。 */
function attachment(obj, name, etag, lastModified, contentType) {
  return new Response(obj.body, {
    headers: {
      'Content-Type': contentType,
      'Content-Length': String(obj.size),
      'Content-Disposition': `attachment; filename="${name}"`,
      ETag: etag,
      'Last-Modified': new Date(lastModified).toUTCString(),
      ...FEED_HEADERS,
    },
  });
}

/**
 * 一个捐赠者的三种文件（.revlog / 旧 .apkg、附加文件、内容密文）：ETag、时刻、R2 键、下载名。feed 下载与管理端下载共用
 * [serveDonorFile]，同一份文件在两处的 ETag / 头一致。
 */
const DONOR_FILES = Object.freeze({
  main: {
    has: (d) => true, etag: fileEtag, at: (d) => d.updated_at,
    key: (d) => donationKey(d.donor_id, d.format || DONATION_FORMATS.apkg),
    name: (d) => `${d.donor_id}.${d.format || DONATION_FORMATS.apkg}`, type: 'application/octet-stream',
  },
  extras: {
    has: (d) => d.extras_updated_at !== null, etag: extrasEtag, at: (d) => d.extras_updated_at,
    key: (d) => extrasKey(d.donor_id, d.extras_obj), name: (d) => `${d.donor_id}.${EXTRAS_SUFFIX}`, type: 'application/gzip',
  },
  content: {
    has: (d) => d.content_updated_at !== null, etag: contentEtag, at: (d) => d.content_updated_at,
    key: (d) => contentKey(d.donor_id, d.content_obj), name: (d) => `${d.donor_id}.${CONTENT_SUFFIX}`,
    type: 'application/octet-stream',
  },
});

/** 下载一个捐赠者的某种文件（没有 404；ETag 命中 304，不读 R2）。`format` 给了就要求主文件是这个格式。 */
async function serveDonorFile(env, request, donorId, kind, format) {
  const spec = DONOR_FILES[kind];
  const d = await donorRow(env, donorId);
  if (!d || !spec.has(d) || (format && (d.format || DONATION_FORMATS.apkg) !== format)) {
    throw new HttpError(404, 'not_found');
  }
  const etag = spec.etag(d);
  if (etagMatches(request, etag)) return new Response(null, { status: 304, headers: { ETag: etag, ...FEED_HEADERS } });
  const obj = await env.MEDIA.get(spec.key(d));
  if (!obj) throw new HttpError(404, 'not_found');
  return attachment(obj, spec.name(d), etag, spec.at(d), spec.type);
}

/**
 * feed 清单：此刻的全部捐赠与全部撤回（实时，不是快照）。消费方定时拉（ETag 不变 = 什么都没变），
 * 按 donorId 比 updatedAt 只下变了的文件；`withdrawn` 里的、以及本地有而 `files` 里没有的，删掉。
 */
async function feedManifest(env, base) {
  const files = (await env.DB.prepare(
    `SELECT donor_id, reviews, cards, bytes, format, updated_at, extras_bytes, extras_updated_at
     FROM srs_donations ORDER BY donor_id`,
  ).all()).results.map((d) => {
    const f = {
      donorId: d.donor_id,
      format: d.format,
      reviews: d.reviews,
      cards: d.cards,
      bytes: d.bytes,
      updatedAt: d.updated_at,
      etag: fileEtag(d),
      url: `${base}${d.donor_id}.${d.format}`,
    };
    // 附加文件可选：没有就不带这几个字段。
    if (d.extras_updated_at !== null) {
      f.extrasUrl = `${base}${d.donor_id}.${EXTRAS_SUFFIX}`;
      f.extrasBytes = d.extras_bytes;
      f.extrasEtag = extrasEtag(d);
    }
    return f;
  });
  const withdrawn = (await env.DB.prepare(
    'SELECT donor_id, withdrawn_at FROM srs_donation_withdrawals ORDER BY donor_id',
  ).all()).results.map((w) => ({ donorId: w.donor_id, withdrawnAt: w.withdrawn_at }));
  return { format: 'fushi-srs-donation-feed', version: 1, files, withdrawn, withdrawnUrl: `${base}withdrawn.txt` };
}

async function downloadRoute(env, request, url) {
  const rest = url.pathname.slice(SRS_DONATION_DOWNLOAD_PATH.length);
  const m = /^([^/]+)(?:\/(.*))?$/.exec(rest);
  if (!m) throw new HttpError(404, 'not_found');
  await liveFeed(env, m[1]);
  const file = m[2] || '';
  const base = feedUrl(url.origin, m[1]);
  if (file === '') {
    const body = await feedManifest(env, base);
    return conditionalText(request, `${JSON.stringify(body, null, 2)}\n`, 'application/json; charset=utf-8');
  }
  if (file === 'withdrawn.txt') {
    const ids = (await env.DB.prepare('SELECT donor_id FROM srs_donation_withdrawals ORDER BY donor_id').all())
      .results.map((w) => w.donor_id);
    return conditionalText(request, ids.length ? `${ids.join('\n')}\n` : '', 'text/plain; charset=utf-8');
  }
  const x = /^([0-9a-f]{32})\.extras\.json\.gz$/.exec(file);
  if (x) return serveDonorFile(env, request, x[1], 'extras');
  const f = /^([0-9a-f]{32})\.(apkg|revlog)$/.exec(file);
  if (!f) throw new HttpError(404, 'not_found');
  return serveDonorFile(env, request, f[1], 'main', f[2]);
}

/**
 * 管理端内容清单：此刻有内容密文的全部捐赠 + 全部撤回。拉取脚本按 donorId 比 updatedAt 只下变了的；
 * `withdrawn` 里的、以及本地有而 `files` 里没有的（撤回 / 用户关掉「词与查词数据」/ .revlog 重传使旧内容作废），删掉本地副本。
 * 每条还带它对齐的 `.revlog` 与（有的话）附加文件的版本与管理端下载路径（训练端要三样对齐的文件；内容文件只存在于
 * `.revlog` 格式的捐赠上，所以 `revlog` 一定有）。
 */
async function contentManifest(env) {
  const files = (await env.DB.prepare(
    `SELECT donor_id, bytes, format, updated_at, extras_bytes, extras_updated_at, content_bytes, content_updated_at
     FROM srs_donations WHERE content_updated_at IS NOT NULL ORDER BY donor_id`,
  ).all()).results.map((d) => ({
    donorId: d.donor_id,
    bytes: d.content_bytes,
    updatedAt: d.content_updated_at,
    revlogUpdatedAt: d.updated_at,
    etag: contentEtag(d),
    path: `${SRS_DONATION_ADMIN_PATH}/content/${d.donor_id}`,
    revlog: {
      bytes: d.bytes, updatedAt: d.updated_at, etag: fileEtag(d), path: `${SRS_DONATION_ADMIN_PATH}/content/${d.donor_id}/revlog`,
    },
    extras: d.extras_updated_at === null ? null : {
      bytes: d.extras_bytes, updatedAt: d.extras_updated_at, etag: extrasEtag(d),
      path: `${SRS_DONATION_ADMIN_PATH}/content/${d.donor_id}/extras`,
    },
  }));
  const withdrawn = (await env.DB.prepare(
    'SELECT donor_id, withdrawn_at FROM srs_donation_withdrawals ORDER BY donor_id',
  ).all()).results.map((w) => ({ donorId: w.donor_id, withdrawnAt: w.withdrawn_at }));
  return { format: 'fushi-srs-donation-content', version: 1, files, withdrawn };
}

/**
 * 管理端下载（attachment；ETag 命中 304；没有 404）：内容密文，或它对齐的 `.revlog` / 附加文件（`/revlog` / `/extras`）。
 * 只给有内容密文的捐赠者：拉取脚本只需要训练用的三样，这条路不变成第二个 feed。
 */
async function downloadContent(env, request, donorId, part) {
  if (!part) return serveDonorFile(env, request, donorId, 'content');
  const d = await donorRow(env, donorId);
  if (!d || d.content_updated_at === null) throw new HttpError(404, 'not_found');
  return part === 'revlog'
    ? serveDonorFile(env, request, donorId, 'main', DONATION_FORMATS.revlog)
    : serveDonorFile(env, request, donorId, 'extras');
}

const SRS_ADMIN_RE = new RegExp(`^${SRS_DONATION_ADMIN_PATH}(/.*)?$`);
const notFound = () => {
  throw new HttpError(404, 'not_found');
};

/**
 * @param {import('./router.js').RouteContext} c
 * @returns {Promise<Response>}
 */
async function donorRoute(c) {
  const m = /^([^/]*)(?:\/(extras|content))?$/.exec(c.params[0]);
  const donorId = m ? m[1] : '';
  if (!DONOR_ID_RE.test(donorId)) throw new HttpError(400, 'bad_donor_id');
  const method = c.request.method;
  if (m[2]) {
    if (method === 'PUT') return putSideFile(c.env, c.request, donorId, c.now, c.ip, m[2]);
    if (method === 'DELETE' && m[2] === 'content') return deleteContent(c.env, c.request, donorId, c.now);
    throw new HttpError(405, 'method_not_allowed');
  }
  if (method === 'PUT') return putDonation(c.env, c.request, donorId, c.now, c.ip);
  if (method === 'GET') return getDonation(c.env, c.request, donorId);
  if (method === 'DELETE') return deleteDonation(c.env, c.request, donorId, c.now);
  throw new HttpError(405, 'method_not_allowed');
}

/**
 * 本模块的路由（属性含义见 router.js）：写入口按 IP 过 auth 限流，读（含 feed 下载）过 read；一律不进边缘缓存。
 * @type {ReadonlyArray<import('./router.js').Route>}
 */
export const SRS_DONATION_ROUTES = Object.freeze([
  {
    method: 'POST', path: `${SRS_DONATION_ADMIN_PATH}/feeds`, limiter: 'auth', cache: 'none', auth: 'basicAdmin',
    doc: '签发长期 feed 凭据',
    handler: async (c) => json(await createDonationFeed(c.env, c.url.origin, (await adminJson(c.request)).label, c.now),
      200, NO_STORE),
  },
  {
    method: 'DELETE', path: new RegExp(`^${SRS_DONATION_ADMIN_PATH}/feeds/(\\d{1,12})$`), limiter: 'auth', cache: 'none',
    auth: 'basicAdmin', doc: '吊销 feed（幂等）',
    handler: async (c) => json(await revokeDonationFeed(c.env, Number(c.params[0]), c.now), 200, NO_STORE),
  },
  {
    method: 'GET', path: `${SRS_DONATION_ADMIN_PATH}/content`, limiter: 'read', cache: 'none', auth: 'basicAdmin',
    doc: '内容密文清单（只给 Fushi 自用，不进 feed）', handler: async (c) => json(await contentManifest(c.env), 200, NO_STORE),
  },
  {
    method: 'GET', path: new RegExp(`^${SRS_DONATION_ADMIN_PATH}/content/([0-9a-f]{32})(?:/(revlog|extras))?$`), limiter: 'read',
    cache: 'none', auth: 'basicAdmin', doc: '下载一份内容密文（/revlog、/extras：它对齐的 .revlog 与附加文件）',
    handler: (c) => downloadContent(c.env, c.request, c.params[0], c.params[1]),
  },
  {
    method: 'GET', path: SRS_DONATION_ADMIN_PATH, limiter: 'read', cache: 'none', auth: 'basicAdmin', doc: '捐赠统计',
    handler: async (c) => json(await donationStats(c.env), 200, NO_STORE),
  },
  {
    method: 'GET', path: { prefix: SRS_DONATION_DOWNLOAD_PATH }, limiter: 'read', cache: 'none', auth: 'linkToken',
    doc: 'feed 下载（清单 / .revlog 或 .apkg / 附加文件 / withdrawn.txt）', handler: (c) => downloadRoute(c.env, c.request, c.url),
  },
  {
    method: 'GET', path: `${SRS_DONATION_PATH}stats`, limiter: 'read', cache: 'none', auth: 'none', doc: '公开统计',
    handler: async (c) => json(await publicStats(c.env), 200, NO_STORE),
  },
  {
    method: ANY, path: `${SRS_DONATION_PATH}stats`, limiter: 'auth', cache: 'none', auth: 'none', doc: '公开统计（其他方法 405）',
    handler: () => {
      throw new HttpError(405, 'method_not_allowed');
    },
  },
  {
    method: 'GET', path: { prefix: SRS_DONATION_PATH }, limiter: 'read', cache: 'none', auth: 'donorKey', doc: '查自己的捐赠',
    handler: donorRoute,
  },
  {
    method: ANY, path: { prefix: SRS_DONATION_PATH }, limiter: 'auth', cache: 'none', auth: 'donorKey',
    doc: '上传（PUT，流式写 R2；:donorId/extras 传附加文件、:donorId/content 传内容密文）/ 撤回（DELETE；:donorId/content 只删内容密文）；其他方法 405', handler: donorRoute,
  },
  { method: 'GET', path: SRS_ADMIN_RE, limiter: 'read', cache: 'none', auth: 'none', doc: '管理组其余路径', handler: notFound },
  { method: ANY, path: SRS_ADMIN_RE, limiter: 'auth', cache: 'none', auth: 'none', doc: '管理组其余路径', handler: notFound },
  {
    method: ANY, path: { prefix: SRS_DONATION_DOWNLOAD_PATH }, limiter: 'auth', cache: 'none', auth: 'none',
    doc: 'feed 下载的其他方法', handler: notFound,
  },
]);
