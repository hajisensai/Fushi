// 安装统计：客户端每天一次的心跳与开发者处理台的统计数据（表结构见 migrations/0011_install_stats.sql、
// 0013_install_verified.sql）。
//
//   POST /v1/ping  {installId, version, platform, channel, locale?, arch?, osVersion?, source?} → 204
//                  + 可选安装证明头 X-Fushi-Install-Key / -Time / -Sig / -Pow（见下）
//
// installId（2026-10-17 起，客户端 fushi_engine/lib/leaderboard/install_identity.dart）：
//   seed = HMAC-SHA256("fushi-install-id-v1", 系统机器标识)，P-256 私钥 = seed 映射到 [1, n−1]，
//   installId = SHA-256(公钥 SPKI) 前 16 字节按 UUID 排版、置 version=4 / variant=10。
//   同一台机器重装不变；**原始机器标识从不上传**，服务端只见到公钥与它的指纹。
//   取不到机器标识的设备回退到本机随机种子（重装即变）。旧客户端（2.10.0-debug 起）发的是
//   纯随机 UUID v4、不带证明头。
//
// 安装证明（verifyInstallProof）：带头 = 声称已验证，任何一项不对都 401（不静默降级）：
//   - Key：base64url(SPKI)，installId 必须 == installIdFromSpki(Key)（install_id_mismatch）；
//   - Time：epoch ms，|now − time| ≤ 5 分钟（stale_install_time）；
//   - Pow：nonce，sha256("fip1|<installId>|<nonce>") 前 INSTALL_POW_BITS 位为 0（install_pow_required）。
//     nonce 只绑 installId，客户端算一次永久复用，服务端每次只验一次哈希，所以每个已验证请求都要求它
//     （比「只在首次登记时要求」少一次查库、没有并发首登的竞态，效果相同：造一个新 id 至少付一次 PoW）；
//   - Sig：ECDSA P-256 / P1363，签 `fushi-install-v1\n` + auth.js 同一套签名串
//     （方法 + 路径 + 时刻 + 请求体哈希）（bad_install_signature）；签名串哈希登记进 used_sigs
//     （account_id = 'install:<installId>'），同一签名串第二次到达 401 install_replayed。
// 不带头 = 未验证（旧客户端 / 自报），照收但 verified = 0。统计页默认只数已验证安装，未验证另列。
// 已验证的安装行不会被未验证心跳改写（防止知道 id 的人用自报心跳篡改它的版本 / 平台）。
//
// 能防什么、不能防什么：服务端核验不了机器标识真假，任何人都能用随机种子造新安装——证明保证的是
// ①冒充不了已有安装（没有私钥签不出它的 id）②每造一个新 id 都要付钥匙生成 + PoW + 每 IP 限流的代价。
// 旧随机 id → 新 id 不做关联：旧 id 没有任何持有证明，接受「旧 → 新」声明等于让任何人把任意旧轨迹
// 嫁接到自己名下；旧 id 只在 2.10.0-debug 的心跳里存在过一天量级，按保留期自然过期。
//
// 地区与设备维度（迁移 0017）：country 取 Cloudflare 按连接 IP 判出的两位国家 / 地区码（request.cf.country，
// 只存这两位码，城市 / 经纬度 / ASN 不落库）；locale（App 界面语言，BCP 47）、arch（宿主 CPU 架构）、
// osVersion（系统大版本）、source（安装来源类别）是客户端可选上报的粗粒度枚举，旧客户端不发记 NULL。
// 服务端只校验形状不校验取值表，新架构 / 新来源不必先升级 Worker。它们跟版本 / 平台一样按「当天第一次
// 心跳」记，统计页按近 30 天活跃安装分组。
//
// 服务端不存 IP：限流靠 Workers Rate Limiting binding（路由表声明 limiter: auth，worker.js 分发器按 IP 过 AUTH_LIMITER），不落 D1。
// 心跳的处理顺序（recordPing）：先做证明的**无状态**检查（头齐全、id == fp(公钥)、时效、PoW，纯 CPU、
// 一次哈希），再读一次 install_days 看当天是否已记过——当天已有已验证记录、或这次本就是未验证的
// 重复心跳，就直接 204：不验签、不写 used_sigs、不写库、不扣预算。只有当天第一次（或把未验证升级成
// 已验证）才验签、登记签名串防重放、扣 'ping' 日预算 1 次、写两行。跳过验签不构成探测口：要过 fp
// 检查就得拿着该安装的公钥，而公钥只在本机与 TLS 内的请求头里，服务端不存、处理台不显示。
// 随机伪造 installId 刷量受 binding（每 IP 每分钟 10 次）和 'ping' 日预算双重限制，超了 503。
//
// 反馈与安装的关联：反馈提交时客户端可带 installId（勾选「附带设备信息」才带），存在 feedback.install_id；
// 同时出示了安装证明的记 feedback.install_verified = 1。反馈接口对证明**宽松**：证明验不过不拒收反馈
// （将来调难度 / 格式漂移不该让老客户端的反馈全部 401），而是丢掉这个不可信的 installId 只收反馈本身。
// 开发者处理台据此展示该安装的版本轨迹、同一安装的其它反馈，以及修复版本是否已装上（installTrail），
// 并标注是否已验证；已验证安装的轨迹只取已验证的心跳日与反馈，知道 id 的人塞不进未验证数据。

import { HttpError, b64urlDecode, hex, sha256, utcDateKey } from './util.js';
import { spend } from './budget.js';
import { SIG_WINDOW_MS, importPublicKey, signingString, verifySignature } from './auth.js';

const DAY_MS = 24 * 3600 * 1000;

export const INSTALL_LIMITS = {
  /** install_days / installs 保留天数（定时任务清理）。 */
  retentionDays: 400,
  /** 安装统计快照的重算间隔（定时任务每 30 分钟检查一次，到期才重算；一次重算 ≈ installs 全表 + install_days 近 60 天 + 窗口前版本首现日的一次扫描，见 installStats）。 */
  snapshotEveryMs: 6 * 3600 * 1000,
  /** 处理台「立即刷新」的冷却：距上次重算不足这么久就不重算，防连点把 D1 日读额度烧光。 */
  snapshotRefreshCooldownMs: 15 * 60 * 1000,
  /** 统计页的日活表显示多少天。 */
  dailyRows: 30,
  /** 版本分布每个发布轨道（正式 / 测试 / 调试 / 认不出）最多列多少个版本，其余并成一行。 */
  topVersionsPerTrack: 10,
  /** 国家 / 地区分布最多列多少个。 */
  topCountries: 60,
  /** 界面语言分布最多列多少个（客户端只有 17 种界面语言，留余量给地区变体）。 */
  topLocales: 30,
  /** 架构 / 系统版本 / 安装来源分布各最多列多少行（按平台 × 取值）。 */
  topDimension: 40,
  /** 留存表列多少个新增日（按首次心跳的 UTC 日）。 */
  retentionCohorts: 60,
  /** 版本升级进度表每个发布轨道列多少个最新版本。 */
  adoptionVersionsPerTrack: 6,
  /** 分国家日活趋势列多少个国家（其余并进「其它」）。 */
  trendCountries: 8,
  /** 反馈详情里同一安装的其它反馈最多列多少条。 */
  relatedFeedback: 20,
};

/** 发心跳的平台：iOS 不发（App Store Connect 自带分析），服务端也不收。 */
export const PING_PLATFORMS = ['android', 'windows', 'macos', 'linux'];
export const PING_CHANNELS = ['stable', 'beta', 'debug'];

const INSTALL_ID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

/** 工作量证明难度（前导 0 位数；与客户端 install_identity.dart `kInstallPowBits` 一致）。 */
export const INSTALL_POW_BITS = 18;
/** 安装签名串的域前缀（与账户签名区分，签名不能跨用途挪用）。 */
export const INSTALL_SIG_PREFIX = 'fushi-install-v1\n';
const INSTALL_POW_PREFIX = 'fip1|';
const POW_NONCE_RE = /^[0-9]{1,15}$/;
export const INSTALL_HEADERS = {
  key: 'X-Fushi-Install-Key',
  time: 'X-Fushi-Install-Time',
  sig: 'X-Fushi-Install-Sig',
  pow: 'X-Fushi-Install-Pow',
};

/** 公钥 SPKI → installId：SHA-256 前 16 字节按 UUID 排版，置 version=4 / variant=10。 */
export async function installIdFromSpki(spkiBytes) {
  const h = (await sha256(spkiBytes)).slice(0, 16);
  h[6] = (h[6] & 0x0f) | 0x40;
  h[8] = (h[8] & 0x3f) | 0x80;
  const x = hex(h);
  return `${x.slice(0, 8)}-${x.slice(8, 12)}-${x.slice(12, 16)}-${x.slice(16, 20)}-${x.slice(20)}`;
}

function leadingZeroBits(bytes, bits) {
  let remaining = bits;
  for (const b of bytes) {
    if (remaining <= 0) return true;
    if (remaining >= 8) {
      if (b !== 0) return false;
      remaining -= 8;
    } else {
      return (b >> (8 - remaining)) === 0;
    }
  }
  return remaining <= 0;
}

/** nonce 是否满足 installId 的工作量证明。 */
export async function installPowValid(installId, nonce, bits = INSTALL_POW_BITS) {
  if (typeof nonce !== 'string' || !POW_NONCE_RE.test(nonce)) return false;
  const digest = await sha256(new TextEncoder().encode(`${INSTALL_POW_PREFIX}${installId}|${nonce}`));
  return leadingZeroBits(digest, bits);
}

/**
 * 安装证明的无状态部分（不碰 D1、不验签）：没带证明头 → null；带了但格式 / 指纹 / 时效 / PoW 不对 → 抛 401；
 * 都对 → 返回给 [completeInstallProof] 用的解析结果。installId 必须已经过 normalizeInstallId。
 */
export async function parseInstallProof(request, installId, now) {
  const h = (name) => request.headers.get(name);
  const present = Object.values(INSTALL_HEADERS).filter((name) => h(name) !== null);
  if (present.length === 0) return null;
  if (present.length !== 4 || !installId) throw new HttpError(401, 'bad_install_proof');
  const spki = b64urlDecode(h(INSTALL_HEADERS.key));
  if (!spki || spki.length < 60 || spki.length > 120) throw new HttpError(401, 'bad_install_proof');
  if (await installIdFromSpki(spki) !== installId) throw new HttpError(401, 'install_id_mismatch');
  const time = Number(h(INSTALL_HEADERS.time));
  if (!Number.isSafeInteger(time)) throw new HttpError(401, 'bad_install_proof');
  if (Math.abs(now - time) > SIG_WINDOW_MS) throw new HttpError(401, 'stale_install_time');
  if (!await installPowValid(installId, h(INSTALL_HEADERS.pow))) throw new HttpError(401, 'install_pow_required');
  return { installId, spki, time, sig: h(INSTALL_HEADERS.sig) };
}

/** 证明的有状态部分：验签 + 签名串登记进 used_sigs 防重放。不对抛 401。 */
export async function completeInstallProof(env, request, proof, bodyBytes) {
  const { installId, spki, time } = proof;
  let publicKey;
  try {
    publicKey = await importPublicKey(spki);
  } catch {
    throw new HttpError(401, 'bad_install_proof');
  }
  const u = new URL(request.url);
  const msg = INSTALL_SIG_PREFIX + await signingString(request.method, u.pathname + u.search, time, bodyBytes);
  if (!await verifySignature(publicKey, proof.sig, msg)) {
    throw new HttpError(401, 'bad_install_signature');
  }
  // 去重键 = 签名串哈希（ECDSA 签名可延展，不能按签名值去重；同 auth.js）。
  const dedup = hex(await sha256(new TextEncoder().encode(msg)));
  const res = await env.DB
    .prepare('INSERT OR IGNORE INTO used_sigs (account_id, sig, time) VALUES (?1, ?2, ?3)')
    .bind(`install:${installId}`, dedup, time)
    .run();
  if (!res.meta || res.meta.changes !== 1) throw new HttpError(401, 'install_replayed');
}

/**
 * 完整核验，返回 true（已验证）/ false（没带证明头 = 未验证）。带了头但任何一项不对都抛 401。
 * installId 必须已经过 normalizeInstallId（null = 请求没带合法 installId，此时带证明头也算错）。
 */
export async function verifyInstallProof(env, request, installId, bodyBytes, now) {
  const proof = await parseInstallProof(request, installId, now);
  if (!proof) return false;
  await completeInstallProof(env, request, proof, bodyBytes);
  return true;
}
const VERSION_RE = /^[A-Za-z0-9.+-]{1,64}$/;
/** BCP 47 的够用子集：语言 2–3 字母 + 至多两个子标签（文字 / 地区），如 zh-Hant-TW、pt-BR。 */
const LOCALE_RE = /^[A-Za-z]{2,3}(?:[-_][A-Za-z0-9]{2,8}){0,2}$/;
/** Cloudflare 的国家码：ISO 3166-1 alpha-2，另有 T1（Tor）/ XX（未知）。 */
const COUNTRY_RE = /^[A-Z][A-Z0-9]$/;
/** 客户端上报的设备维度：只校验形状（小写枚举词 / 版本记号），不校验取值表。 */
const DIMENSION_RE = {
  arch: /^[a-z0-9_]{1,16}$/,
  osVersion: /^[A-Za-z0-9._-]{1,32}$/,
  source: /^[a-z_]{1,24}$/,
};

/** 可选维度字段：没带 / null → null；带了但形状不对 → 400 bad_<field>。 */
function optionalDimension(body, field) {
  const v = body[field];
  if (v === undefined || v === null) return null;
  if (typeof v !== 'string' || !DIMENSION_RE[field].test(v)) {
    throw new HttpError(400, `bad_${field.replace(/[A-Z]/g, (c) => `_${c.toLowerCase()}`)}`);
  }
  return v;
}

/** request.cf.country → 两位大写码；本地 / 测试环境没有 cf 或值不合法 → null。 */
export function requestCountry(request) {
  const c = request?.cf?.country;
  return typeof c === 'string' && COUNTRY_RE.test(c) ? c : null;
}

/**
 * 心跳里的界面语言：没带 / null → null；带了但不是字符串或形状不对 → 400 bad_locale。
 * 规范成「语言小写、文字首字母大写、地区大写」，下划线改连字符（zh_cn → zh-CN）。
 */
export function normalizeLocale(v) {
  if (v === undefined || v === null) return null;
  if (typeof v !== 'string' || !LOCALE_RE.test(v)) throw new HttpError(400, 'bad_locale');
  return v.split(/[-_]/).map((part, i) => {
    if (i === 0) return part.toLowerCase();
    if (part.length === 4 && /^[A-Za-z]+$/.test(part)) return part[0].toUpperCase() + part.slice(1).toLowerCase();
    return part.length === 2 ? part.toUpperCase() : part;
  }).join('-');
}

/** 合法的 installId（小写 UUID v4）原样返回，否则 null。 */
export function normalizeInstallId(v) {
  return typeof v === 'string' && INSTALL_ID_RE.test(v) ? v : null;
}

export function normalizePing(body) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw new HttpError(400, 'bad_json');
  const installId = normalizeInstallId(body.installId);
  if (!installId) throw new HttpError(400, 'bad_install_id');
  if (typeof body.version !== 'string' || !VERSION_RE.test(body.version)) throw new HttpError(400, 'bad_version');
  if (!PING_PLATFORMS.includes(body.platform)) throw new HttpError(400, 'bad_platform');
  if (!PING_CHANNELS.includes(body.channel)) throw new HttpError(400, 'bad_channel');
  return {
    installId,
    version: body.version,
    platform: body.platform,
    channel: body.channel,
    locale: normalizeLocale(body.locale),
    arch: optionalDimension(body, 'arch'),
    osVersion: optionalDimension(body, 'osVersion'),
    source: optionalDimension(body, 'source'),
  };
}

/**
 * POST /v1/ping。request / bodyBytes 用来核验安装证明。顺序见文件头：无状态检查 → 查当天是否已记过
 * （已有已验证记录，或这次是未验证的重复心跳 → 直接返回，不验签、不写库、不扣预算）→ 验签 + 防重放 → 写。
 */
export async function recordPing(env, request, bodyBytes, body, now) {
  const p = normalizePing(body);
  const proof = await parseInstallProof(request, p.installId, now);
  const day = utcDateKey(now);
  const seen = await env.DB.prepare('SELECT verified FROM install_days WHERE day = ?1 AND install_id = ?2')
    .bind(day, p.installId).first();
  if (seen && (seen.verified === 1 || !proof)) return;
  if (proof) await completeInstallProof(env, request, proof, bodyBytes);
  const verified = proof ? 1 : 0;
  const country = requestCountry(request);
  await spend(env, 'ping', 1, now);
  // 未验证的心跳不改写已验证的行（DO UPDATE 的 WHERE）；已验证的心跳可以把同 id 的未验证行升级。
  await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO install_days
         (day, install_id, platform, channel, version, verified, country, locale, arch, os_version, source)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
       ON CONFLICT (day, install_id) DO UPDATE SET
         platform = ?3, channel = ?4, version = ?5, verified = ?6, country = ?7, locale = ?8,
         arch = ?9, os_version = ?10, source = ?11
       WHERE ?6 > install_days.verified`,
    ).bind(day, p.installId, p.platform, p.channel, p.version, verified, country, p.locale,
      p.arch, p.osVersion, p.source),
    env.DB.prepare(
      // 维度这次拿不到（本地开发无 cf、旧客户端不发、设备信息读失败）就保留上次的值。
      `INSERT INTO installs
         (install_id, first_seen, last_seen, platform, channel, version, verified, country, locale, arch, os_version, source)
       VALUES (?1, ?2, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
       ON CONFLICT (install_id) DO UPDATE SET
         last_seen = MAX(last_seen, ?2), platform = ?3, channel = ?4, version = ?5, verified = ?6,
         country = COALESCE(?7, installs.country), locale = COALESCE(?8, installs.locale),
         arch = COALESCE(?9, installs.arch), os_version = COALESCE(?10, installs.os_version),
         source = COALESCE(?11, installs.source)
       WHERE ?6 >= installs.verified`,
    ).bind(p.installId, now, p.platform, p.channel, p.version, verified, country, p.locale,
      p.arch, p.osVersion, p.source),
  ]);
}

/** 定时任务：清掉超出保留期的心跳记录。 */
export async function purgeInstallStats(env, now) {
  const cutoff = now - INSTALL_LIMITS.retentionDays * DAY_MS;
  await env.DB.prepare('DELETE FROM install_days WHERE day < ?1').bind(utcDateKey(cutoff)).run();
  await env.DB.prepare('DELETE FROM installs WHERE last_seen < ?1').bind(cutoff).run();
}

/**
 * 读安装统计快照：{computedAt, stats}；还没有快照（刚迁移完、定时任务还没跑）→ null。
 * 处理台与 stats.json 只走这里，不现场调 installStats（见迁移 0021 文件头）。
 */
export async function installStatsSnapshot(env) {
  const row = await env.DB.prepare('SELECT computed_at, data FROM install_stats_snapshot WHERE id = 1').first();
  return row ? { computedAt: row.computed_at, stats: JSON.parse(row.data) } : null;
}

/**
 * 按间隔重算安装统计快照。定时任务调用时距上次不足 snapshotEveryMs 就跳过；处理台手动刷新传
 * force，仍受 snapshotRefreshCooldownMs 冷却约束。返回是否真的重算了。
 */
export async function refreshInstallStatsSnapshot(env, now, { force = false } = {}) {
  const last = await env.DB.prepare('SELECT computed_at FROM install_stats_snapshot WHERE id = 1').first();
  if (last) {
    const age = now - last.computed_at;
    const minAge = force ? INSTALL_LIMITS.snapshotRefreshCooldownMs : INSTALL_LIMITS.snapshotEveryMs;
    if (age >= 0 && age < minAge) return false;
  }
  await writeInstallStatsSnapshot(env, now);
  return true;
}

async function writeInstallStatsSnapshot(env, now) {
  const stats = await installStats(env, now);
  await env.DB.prepare(
    `INSERT INTO install_stats_snapshot (id, computed_at, data) VALUES (1, ?1, ?2)
     ON CONFLICT (id) DO UPDATE SET computed_at = excluded.computed_at, data = excluded.data`,
  ).bind(now, JSON.stringify(stats)).run();
}

/**
 * 处理台取统计：读快照；没有快照时现场算一次并存下（只在部署后第一次发生，入口都要开发者会话，
 * 不会被外部请求踩踏）。
 */
export async function loadInstallStats(env, now) {
  const snap = await installStatsSnapshot(env);
  if (snap && snap.stats?.shape === INSTALL_STATS_SHAPE) return snap;
  // 没有快照，或快照是旧结构（刚部署了改结构的版本、定时任务还没跑）：现场重算，不受冷却约束——
  // 旧结构喂给新页面只会 500。
  await writeInstallStatsSnapshot(env, now);
  return installStatsSnapshot(env);
}

/**
 * 快照结构版本：installStats 返回值的形状一变就加一，loadInstallStats 见到旧形状就现场重算。
 * 2 = versions / adoption 改成按发布轨道分组。
 */
export const INSTALL_STATS_SHAPE = 2;

/**
 * @typedef {{install_id: string, first_seen: number, last_seen: number, platform: string, channel: string,
 *   version: string, verified: number, country: string|null, locale: string|null, arch: string|null,
 *   os_version: string|null, source: string|null}} InstallRow
 * @typedef {{day: string, install_id: string, verified: number, platform: string, version: string,
 *   country: string|null}} InstallDayRow
 */

/**
 * 统计要读的 install_days 窗口起点（UTC 日）：各指标所需窗口的最大者——日活表 / 月活 / 国家趋势 30 天、
 * 版本升级进度 30 天、留存最近 retentionCohorts 个新增日（其后续窗口都在该日之后）。
 * @param {number} now
 * @returns {string}
 */
function statsWindowStart(now) {
  const today = utcDateKey(now);
  const starts = [
    utcDateKey(now - (INSTALL_LIMITS.dailyRows - 1) * DAY_MS),
    utcDateKey(now - 29 * DAY_MS),
    utcDateKey(now - 29 * DAY_MS),
    addDays(today, -(INSTALL_LIMITS.retentionCohorts - 1)),
  ];
  return starts.reduce((a, b) => (b < a ? b : a));
}

/**
 * 整张 installs 表只读一次（≈ 每安装一行）。
 * @param {*} env
 * @returns {Promise<InstallRow[]>}
 */
async function loadInstallRows(env) {
  return (await env.DB.prepare(
    `SELECT install_id, first_seen, last_seen, platform, channel, version, verified, country, locale, arch,
            os_version, source FROM installs`,
  ).all()).results;
}

/**
 * install_days 只读 [statsWindowStart, ∞) 的行（走 PK (day, install_id) 的前缀范围，读量 ≈ 窗口内行数）。
 * @param {*} env
 * @param {number} now
 * @returns {Promise<InstallDayRow[]>}
 */
async function loadWindowDays(env, now) {
  return (await env.DB.prepare(
    'SELECT day, install_id, verified, platform, version, country FROM install_days WHERE day >= ?1',
  ).bind(statsWindowStart(now)).all()).results;
}

/**
 * 全历史里最早的已验证心跳日（留存的 seeded 判定）。钉在部分索引 idx_install_days_verified_day（迁移 0035，旧库由 0037 补齐）上
 * 按 day 序取第一条就停，读 1 行。不交给规划器挑：idx_install_days_version_first 对这条也是覆盖索引，
 * 规划器会改走「整条部分索引扫一遍 + 临时 B 树排序」，读量 ≈ 全部已验证行。
 * @param {*} env
 * @returns {Promise<string|null>}
 */
async function firstVerifiedDay(env) {
  const row = await env.DB.prepare(
    'SELECT day FROM install_days INDEXED BY idx_install_days_verified_day WHERE verified = 1 ORDER BY day LIMIT 1',
  ).first();
  return row?.day ?? null;
}

/**
 * SQLite 的 TEXT 二进制比较（UTF-8 字节序 = 码点序）加 NULL 最小：复刻 ORDER BY 列的次序键语义。
 * @param {string|null} a
 * @param {string|null} b
 * @returns {number}
 */
function compareBinary(a, b) {
  if (a === b) return 0;
  if (a === null || a === undefined) return -1;
  if (b === null || b === undefined) return 1;
  const ia = a[Symbol.iterator]();
  const ib = b[Symbol.iterator]();
  for (;;) {
    const x = ia.next();
    const y = ib.next();
    if (x.done || y.done) return x.done === y.done ? 0 : (x.done ? -1 : 1);
    const d = x.value.codePointAt(0) - y.value.codePointAt(0);
    if (d) return d;
  }
}

/**
 * GROUP BY [keys] + COUNT(*)，再 ORDER BY n DESC, keys...（NULL 最前、TEXT 二进制序）并截 limit。
 * @template T
 * @param {T[]} rows
 * @param {(r: T) => (string|null)[]} keysOf
 * @param {number} [limit]
 * @returns {{keys: (string|null)[], n: number}[]}
 */
function groupCountSorted(rows, keysOf, limit = Infinity) {
  /** @type {Map<string, {keys: (string|null)[], n: number}>} */
  const groups = new Map();
  for (const r of rows) {
    const keys = keysOf(r);
    const id = JSON.stringify(keys);
    const g = groups.get(id);
    if (g) g.n += 1;
    else groups.set(id, { keys, n: 1 });
  }
  const sorted = [...groups.values()].sort((a, b) => {
    if (a.n !== b.n) return b.n - a.n;
    for (let i = 0; i < a.keys.length; i++) {
      const d = compareBinary(a.keys[i], b.keys[i]);
      if (d) return d;
    }
    return 0;
  });
  return sorted.slice(0, limit);
}

/**
 * 统计页数据。日活按 UTC 日；「活跃安装」= 窗口内至少发过一次心跳的安装。
 * 版本 / 平台 / 通道 / 国家地区 / 界面语言 / 架构 / 系统版本 / 安装来源分布取近 30 天活跃安装各自
 * 最近一次上报的值（0017 新增的维度为 NULL 的归成 null：0017 之前的记录、没有 cf 的请求、旧客户端）。
 * 架构 / 系统版本 / 安装来源按平台分开（Android 的 arm 与 Windows 的 arm 不是一回事）。
 * 另有留存（retention）、版本升级进度（adoption）、分国家日活趋势（countryTrend），见各自函数。
 *
 * 默认口径只数**已验证**安装（verified = 1，出示了安装证明）：未验证的心跳只来自 2.10.0-debug
 * 的旧客户端或自报伪造，混进去会让刷量直接抬高主数字。未验证的另给一组计数（unverified），
 * 统计页并列显示，旧客户端淘汰后它应当归零。
 *
 * 读量（D1 按扫描行数计费）：每张表只读一次、所有聚合在 JS 里算——installs 全表一条查询（≈ 安装数），
 * install_days 只读窗口（statsWindowStart，≈ 60 天的行）一条查询，外加「最早已验证日」几行与
 * 「窗口前的版本首现日」一条（见 adoptionFirstDays）。2026-12 前是 ≈ 20 条各扫全表的聚合
 * （一次约 60–75 万行）。输出与旧的逐条 SQL 实现逐字节一致（test/installs.test.js 有旧实现对照）。
 * @param {*} env
 * @param {number} now
 * @returns {Promise<object>}
 */
export async function installStats(env, now) {
  const [installs, days, first] = await Promise.all([
    loadInstallRows(env), loadWindowDays(env, now), firstVerifiedDay(env),
  ]);
  const today = utcDateKey(now);
  const since = (n) => utcDateKey(now - (n - 1) * DAY_MS);
  /** 窗口内 [n] 天里发过心跳的不同安装数。 */
  const distinct = (n, verified) => {
    const from = since(n);
    return new Set(days.filter((r) => r.day >= from && r.verified === verified).map((r) => r.install_id)).size;
  };
  const dailyFrom = since(INSTALL_LIMITS.dailyRows);
  /** @type {Map<string, {day: string, n: number, unverified: number, platforms: Record<string, number>}>} */
  const byDay = new Map();
  for (const r of days) {
    if (r.day < dailyFrom) continue;
    let d = byDay.get(r.day);
    if (!d) {
      d = { day: r.day, n: 0, unverified: 0, platforms: Object.fromEntries(PING_PLATFORMS.map((p) => [p, 0])) };
      byDay.set(r.day, d);
    }
    if (r.verified === 1) {
      d.n += 1;
      if (d.platforms[r.platform] !== undefined) d.platforms[r.platform] += 1;
    }
    if (r.verified === 0) d.unverified += 1;
  }
  const daily = [...byDay.values()].sort((a, b) => compareBinary(b.day, a.day));
  const newByDay = {};
  const freshFrom = Date.parse(`${dailyFrom}T00:00:00Z`);
  for (const r of installs) {
    if (r.verified !== 1 || r.first_seen < freshFrom) continue;
    const d = utcDateKey(r.first_seen);
    newByDay[d] = (newByDay[d] ?? 0) + 1;
  }
  const activeSince = now - 30 * DAY_MS;
  const active = installs.filter((r) => r.verified === 1 && r.last_seen >= activeSince);
  const dist = (col, limit) => groupCountSorted(active, (r) => [r[col]], limit).map((g) => ({ key: g.keys[0], n: g.n }));
  const distByPlatform = (col) => groupCountSorted(active, (r) => [r.platform, r[col]], INSTALL_LIMITS.topDimension)
    .map((g) => ({ platform: g.keys[0], value: g.keys[1], n: g.n }));
  const totalOf = (verified) => installs.filter((r) => r.verified === verified).length;
  const todayRow = daily.find((r) => r.day === today);
  return {
    shape: INSTALL_STATS_SHAPE,
    today,
    dau: todayRow?.n ?? 0,
    wau: distinct(7, 1),
    mau: distinct(30, 1),
    total: totalOf(1),
    unverified: {
      dau: todayRow?.unverified ?? 0,
      wau: distinct(7, 0),
      mau: distinct(30, 0),
      total: totalOf(0),
    },
    daily: daily.map((r) => ({
      day: r.day,
      n: r.n,
      unverified: r.unverified,
      fresh: newByDay[r.day] ?? 0,
      platforms: r.platforms,
    })),
    platforms: dist('platform', PING_PLATFORMS.length),
    channels: dist('channel', PING_CHANNELS.length),
    versions: versionsByTrack(groupCountSorted(active, (r) => [r.version]).map((g) => ({ version: g.keys[0], n: g.n }))),
    countries: dist('country', INSTALL_LIMITS.topCountries),
    locales: dist('locale', INSTALL_LIMITS.topLocales),
    archs: distByPlatform('arch'),
    osVersions: distByPlatform('os_version'),
    sources: distByPlatform('source'),
    retention: computeRetention(installs, days, first, now),
    adoption: await computeAdoption(env, installs, days, now),
    countryTrend: computeCountryTrend(days, now),
  };
}

/** 留存窗口：[首日 + from, 首日 + to] 里任何一天有已验证心跳即算留存。 */
export const RETENTION_WINDOWS = [
  { key: 'd1', from: 1, to: 1 },
  { key: 'd7', from: 7, to: 13 },
  { key: 'd30', from: 30, to: 59 },
];

function addDays(day, n) {
  return utcDateKey(Date.parse(`${day}T00:00:00Z`) + n * DAY_MS);
}

/**
 * 按首次心跳的 UTC 日分组的留存：每组新增数与次日 / 第 7–13 天 / 第 30–59 天仍有已验证心跳的安装数。
 * 窗口还没完整过去（窗口末日 ≥ 今天）的格子给 null，不拿半截数据冒充比例。
 * 记录起始那天（最早的心跳日）的「新增」混着统计上线前就在用的存量安装，标 seeded。
 * @param {*} env
 * @param {number} now
 */
export async function retentionCohorts(env, now) {
  const [installs, days, first] = await Promise.all([
    loadInstallRows(env), loadWindowDays(env, now), firstVerifiedDay(env),
  ]);
  return computeRetention(installs, days, first, now);
}

/**
 * [retentionCohorts] 的纯计算：[days] 须覆盖 statsWindowStart 之后的全部行，[first] 是全历史最早已验证日。
 * @param {InstallRow[]} installs
 * @param {InstallDayRow[]} days
 * @param {string|null} first
 * @param {number} now
 */
function computeRetention(installs, days, first, now) {
  const today = utcDateKey(now);
  const since = Date.parse(`${addDays(today, -(INSTALL_LIMITS.retentionCohorts - 1))}T00:00:00Z`);
  /** @type {Map<string, string[]>} 安装 → 已验证心跳日 */
  const seen = new Map();
  for (const d of days) {
    if (d.verified !== 1) continue;
    const list = seen.get(d.install_id);
    if (list) list.push(d.day);
    else seen.set(d.install_id, [d.day]);
  }
  /** @type {Map<string, {day: string, n: number, hits: Record<string, number>}>} */
  const cohorts = new Map();
  for (const r of installs) {
    if (r.verified !== 1 || r.first_seen < since) continue;
    const day = utcDateKey(r.first_seen);
    let c = cohorts.get(day);
    if (!c) {
      c = { day, n: 0, hits: Object.fromEntries(RETENTION_WINDOWS.map((w) => [w.key, 0])) };
      cohorts.set(day, c);
    }
    c.n += 1;
    const own = seen.get(r.install_id) ?? [];
    for (const w of RETENTION_WINDOWS) {
      const lo = addDays(day, w.from);
      const hi = addDays(day, w.to);
      if (own.some((x) => x >= lo && x <= hi)) c.hits[w.key] += 1;
    }
  }
  return [...cohorts.values()].sort((a, b) => compareBinary(b.day, a.day)).map((c) => ({
    day: c.day,
    n: c.n,
    seeded: c.day === first,
    ...Object.fromEntries(RETENTION_WINDOWS.map((w) => [w.key, addDays(c.day, w.to) < today ? c.hits[w.key] : null])),
  }));
}

/** 版本串的发布轨道：'' = 正式，'beta' / 'debug' = 预发布；认不出 → null。 */
export function versionTrack(v) {
  const m = VERSION_PARTS_RE.exec(String(v || '').trim().replace(/\+.*$/, ''));
  return m ? (m[4] || '') : null;
}

/** 统计页分组展示的轨道顺序；认不出的版本（null）排最后。 */
export const VERSION_TRACKS = ['', 'beta', 'debug', null];

/**
 * 版本分布按发布轨道分组：每组 {track, total, rows: 前 topVersionsPerTrack 个 {key, n}, other: 其余合计}。
 * 调试包一天一个版本号，混在一张「前 N」里会把正式版挤出去，所以各轨道各取前 N、比例按组内算。
 * [rows] 是 {version, n}，已按人数降序；没有安装的轨道不出组。
 */
export function versionsByTrack(rows) {
  const sum = (xs) => xs.reduce((a, r) => a + r.n, 0);
  return VERSION_TRACKS.map((track) => {
    const own = rows.filter((r) => versionTrack(r.version) === track);
    const top = own.slice(0, INSTALL_LIMITS.topVersionsPerTrack);
    return {
      track,
      total: sum(own),
      rows: top.map((r) => ({ key: r.version, n: r.n })),
      other: sum(own) - sum(top),
    };
  }).filter((g) => g.total > 0);
}

/** 同轨道两个版本串谁新：正数 = a 更新；认不出的按字符串比，只用于排序。 */
function compareVersions(a, b) {
  const strip = (v) => String(v || '').trim().replace(/\+.*$/, '');
  const pa = VERSION_PARTS_RE.exec(strip(a));
  const pb = VERSION_PARTS_RE.exec(strip(b));
  if (!pa || !pb) return strip(a) < strip(b) ? -1 : strip(a) > strip(b) ? 1 : 0;
  for (const i of [1, 2, 3, 5]) {
    const d = Number(pa[i] ?? -1) - Number(pb[i] ?? -1);
    if (d) return d;
  }
  return 0;
}

/**
 * 版本升级进度，按发布轨道分组：每组 {track, peers, rows}。rows 是该轨道近 30 天出现过的版本里
 * 最新的 adoptionVersionsPerTrack 个（按版本号从新到旧，不按首次出现日——调试包天天出新号，
 * 按日期混排会把正式 / 测试版挤出表；旁支客户端报的低版本号也不该排到前面），各自在「同一轨道的
 * 近 7 日活跃已验证安装」（peers）里有多少已装到该版本或更新（reached，判据同 versionIncludes）、
 * 多少正好停在这个版本（exact）。firstDay 是该版本第一次出现在已验证心跳里的日子（≈ 发布日）。
 * 认不出轨道的版本没有可比的分母，不进这张表（版本分布里另列）。
 * @param {*} env
 * @param {number} now
 */
export async function versionAdoption(env, now) {
  return computeAdoption(env, await loadInstallRows(env), await loadWindowDays(env, now), now);
}

/**
 * 窗口外（day < statsWindowStart）已验证心跳里 [versions] 各自最早出现的日子；版本没在窗口外出现过则无键。
 * 每个版本走部分索引 idx_install_days_version_first（迁移 0035）按 day 升序取第一条就停，一个版本读约 1 行；
 * 不写成 MIN(day) … GROUP BY（那会把每个版本窗口前的全部行都读一遍）。
 * @param {*} env
 * @param {number} now
 * @param {string[]} versions
 * @returns {Promise<Map<string, string>>}
 */
async function adoptionFirstDays(env, now, versions) {
  if (versions.length === 0) return new Map();
  const rows = (await env.DB.prepare(
    `SELECT v.value AS version,
       (SELECT d.day FROM install_days d INDEXED BY idx_install_days_version_first
         WHERE d.version = v.value AND d.verified = 1 AND d.day < ?1 ORDER BY d.day LIMIT 1) AS first_day
     FROM json_each(?2) v`,
  ).bind(statsWindowStart(now), JSON.stringify(versions)).all()).results;
  return new Map(rows.filter((r) => r.first_day !== null).map((r) => [r.version, r.first_day]));
}

/**
 * [versionAdoption] 的计算：版本取自窗口行，仅对最终入表的版本再查一次窗口前的首现日。
 * @param {*} env
 * @param {InstallRow[]} installs
 * @param {InstallDayRow[]} days
 * @param {number} now
 */
async function computeAdoption(env, installs, days, now) {
  const cutoff = utcDateKey(now - 29 * DAY_MS);
  /** @type {Map<string, {version: string, maxDay: string, firstDay: string}>} */
  const seen = new Map();
  for (const d of days) {
    if (d.verified !== 1) continue;
    const v = seen.get(d.version);
    if (!v) seen.set(d.version, { version: d.version, maxDay: d.day, firstDay: d.day });
    else {
      if (d.day > v.maxDay) v.maxDay = d.day;
      if (d.day < v.firstDay) v.firstDay = d.day;
    }
  }
  // 旧 SQL 是 GROUP BY version（升序）后再稳定排序：版本号比较并列时保持二进制升序。
  const versions = [...seen.values()].filter((v) => v.maxDay >= cutoff)
    .sort((a, b) => compareBinary(a.version, b.version));
  const active = installs.filter((r) => r.verified === 1 && r.last_seen >= now - 7 * DAY_MS);
  const strip = (v) => String(v || '').trim().replace(/\+.*$/, '');
  const picked = VERSION_TRACKS.filter((t) => t !== null).map((track) => ({
    track,
    peers: active.filter((a) => versionTrack(a.version) === track),
    top: versions
      .filter((v) => versionTrack(v.version) === track)
      .sort((a, b) => compareVersions(b.version, a.version))
      .slice(0, INSTALL_LIMITS.adoptionVersionsPerTrack),
  }));
  const earlier = await adoptionFirstDays(env, now, picked.flatMap((p) => p.top.map((v) => v.version)));
  return picked.map(({ track, peers, top }) => ({
    track,
    peers: peers.length,
    rows: top.map((v) => ({
      version: v.version,
      firstDay: earlier.get(v.version) ?? v.firstDay,
      reached: peers.filter((a) => versionIncludes(a.version, v.version) === true).length,
      exact: peers.filter((a) => strip(a.version) === strip(v.version)).length,
    })),
  })).filter((g) => g.rows.length > 0);
}

/**
 * 分国家日活趋势：近 dailyRows 天里已验证日活最多的 trendCountries 个国家（含 null = 未记录），
 * 每天各自的日活，其余国家并进 other。
 * @param {*} env
 * @param {number} now
 */
export async function countryTrend(env, now) {
  return computeCountryTrend(await loadWindowDays(env, now), now);
}

/**
 * @param {InstallDayRow[]} allDays
 * @param {number} now
 */
function computeCountryTrend(allDays, now) {
  const since = utcDateKey(now - (INSTALL_LIMITS.dailyRows - 1) * DAY_MS);
  const rows = allDays.filter((d) => d.verified === 1 && d.day >= since);
  const top = groupCountSorted(rows, (r) => [r.country], INSTALL_LIMITS.trendCountries).map((g) => g.keys[0]);
  const days = new Map();
  for (const c of rows) {
    if (!days.has(c.day)) days.set(c.day, { day: c.day, counts: top.map(() => 0), other: 0 });
    const row = days.get(c.day);
    const i = top.indexOf(c.country);
    if (i >= 0) row.counts[i] += 1;
    else row.other += 1;
  }
  return { countries: top, days: [...days.values()].sort((a, b) => (a.day < b.day ? 1 : -1)) };
}

const VERSION_PARTS_RE = /^(\d+)\.(\d+)\.(\d+)(?:-(beta|debug)\.(\d+))?$/;

/**
 * 安装版本 [installed] 是否已包含发布版本 [release]：true / false / null（判断不了）。
 * 与 App 的判据同口径（update_checker_release.dart 的 isUpdateVersionNewer）的简化版：
 * 去掉 `+build` 后同串即包含；只比同一轨道（正式 / beta / debug）的版本，基版本高者更晚，
 * 同基按预发布尾号（release sequence）比；正式版同基没有序号 → 判断不了。
 */
export function versionIncludes(installed, release) {
  const strip = (v) => String(v || '').trim().replace(/\+.*$/, '');
  const a = strip(installed);
  const b = strip(release);
  if (!a || !b) return null;
  if (a === b) return true;
  const pa = VERSION_PARTS_RE.exec(a);
  const pb = VERSION_PARTS_RE.exec(b);
  if (!pa || !pb || (pa[4] || '') !== (pb[4] || '')) return null;
  for (let i = 1; i <= 3; i += 1) {
    if (Number(pa[i]) !== Number(pb[i])) return Number(pa[i]) > Number(pb[i]);
  }
  if (pa[5] === undefined || pb[5] === undefined) return null;
  return Number(pa[5]) >= Number(pb[5]);
}

/**
 * 反馈详情里的安装信息：最近一次心跳、版本轨迹（每个版本首末出现的日子）、同一安装的其它反馈。
 * 反馈没带 installId → null；带了但该安装从没发过心跳（关了统计 / 已过保留期）→ install 为 null。
 */
export async function installTrail(env, installId, feedbackId, feedbackVerified = false) {
  if (!installId) return null;
  const install = await env.DB.prepare('SELECT * FROM installs WHERE install_id = ?1').bind(installId).first();
  const installVerified = install?.verified === 1;
  // 未验证的反馈声称自己属于一个已验证安装：id 谁都能抄，不把那个安装的轨迹 / 其它反馈挂到它上面。
  if (installVerified && !feedbackVerified) {
    return {
      installId, verified: false, claimsVerifiedInstall: true, install: null, versions: [], related: [],
    };
  }
  // 已验证安装只取已验证的心跳日与反馈：知道 id 的人用自报心跳 / 反馈塞进来的数据不进轨迹。
  const onlyVerified = installVerified ? 1 : 0;
  const versions = (await env.DB.prepare(
    `SELECT version, MIN(day) AS first_day, MAX(day) AS last_day FROM install_days
     WHERE install_id = ?1 AND verified >= ?2 GROUP BY version ORDER BY first_day`,
  ).bind(installId, onlyVerified).all()).results;
  const related = (await env.DB.prepare(
    `SELECT id, title, status, created_at FROM feedback
     WHERE install_id = ?1 AND id != ?2 AND install_verified >= ?4 ORDER BY created_at DESC LIMIT ?3`,
  ).bind(installId, feedbackId, INSTALL_LIMITS.relatedFeedback, onlyVerified).all()).results;
  return {
    installId,
    // 这条反馈提交时是否出示了该安装的证明（签名 + PoW）。
    verified: Boolean(feedbackVerified),
    claimsVerifiedInstall: false,
    install: install
      ? {
        verified: install.verified === 1,
        firstSeen: install.first_seen,
        lastSeen: install.last_seen,
        platform: install.platform,
        channel: install.channel,
        version: install.version,
        country: install.country ?? null,
        locale: install.locale ?? null,
        arch: install.arch ?? null,
        osVersion: install.os_version ?? null,
        source: install.source ?? null,
      }
      : null,
    versions: versions.map((v) => ({ version: v.version, firstDay: v.first_day, lastDay: v.last_day })),
    related: related.map((r) => ({ id: r.id, title: r.title, status: r.status, createdAt: r.created_at })),
  };
}
