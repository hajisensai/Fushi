// SRS 复习历史捐赠（src/srs_donations.js，迁移 0027）：上传 / 覆盖 / 查询 / 撤回、限流与配额、长期 feed 下载（迁移 0029）、公开统计。
import { describe, expect, it, vi } from 'vitest';
import { call, makeEnv, nextIp } from './harness.js';
import worker from '../src/worker.js';
import { SRS_DONATION_LIMITS, contentKey, donationKey, donorKeyHash, extrasKey } from '../src/srs_donations.js';
import { poolQuota } from '../src/budget.js';
import { parseArgs, requestOf } from '../scripts/srs_donation_feed.mjs';
import { parseArgs as pullArgs, planSync, pullContent } from '../scripts/srs_content_pull.mjs';
import { mkdtempSync, existsSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const NOW = Date.UTC(2026, 10, 26, 12);
const HOUR = 3600 * 1000;
const DAY = 24 * HOUR;
const basic = { Authorization: `Basic ${btoa('admin:pw')}` };

/** 第 n 个捐赠者：donorId 32 位 hex、donorKey 64 位 hex。 */
function donor(n) {
  const h = n.toString(16).padStart(8, '0');
  return { id: `${h}${'a'.repeat(24)}`, key: `${h}${'b'.repeat(56)}` };
}

/** Dataset 字段 1（revlogs）的 tag 开头的假 .revlog。 */
function revlog(n = 64, fill = 5) {
  const b = new Uint8Array(n).fill(fill);
  b[0] = 0x0a;
  return b;
}

/** zip 魔数开头的假 apkg。 */
function apkg(n = 64, fill = 7) {
  const b = new Uint8Array(n).fill(fill);
  b.set([0x50, 0x4b, 0x03, 0x04], 0);
  return b;
}

function put(env, d, bytes, opts = {}) {
  const headers = {
    Authorization: `Bearer ${opts.key ?? d.key}`,
    'Content-Type': 'application/octet-stream',
    'CF-Connecting-IP': opts.ip ?? nextIp(),
    'x-donation-reviews': ('reviews' in opts ? opts.reviews : '1234'),
    'x-donation-cards': ('cards' in opts ? opts.cards : '200'),
    'x-donation-app-version': ('version' in opts ? opts.version : '1.2.3+45'),
    // 不给 = 旧客户端（不带格式头，按 apkg 收）。
    'x-donation-format': opts.format ?? null,
  };
  const length = opts.length === undefined ? bytes.length : opts.length;
  if (length !== null) headers['Content-Length'] = String(length);
  for (const [k, v] of Object.entries(headers)) if (v === null) delete headers[k];
  return call(env, 'PUT', `/v1/srs-donations/${opts.id ?? d.id}`, { body: bytes, headers, now: opts.now ?? NOW, ctx: opts.ctx });
}

function withKey(env, method, d, opts = {}) {
  return call(env, method, `/v1/srs-donations/${d.id}`, {
    headers: { Authorization: `Bearer ${opts.key ?? d.key}` },
    now: opts.now ?? NOW,
  });
}

/** 捐赠专用配额池（budget.js 'donation'，迁移 0027）；视频池 / 普通池不该被捐赠动到。 */
const donationBytes = (env) => env.DB.raw.prepare('SELECT donation_bytes FROM media_usage').get().donation_bytes;
const otherPools = (env) => env.DB.raw.prepare('SELECT bytes, video_bytes FROM media_usage').get();
const row = (env, id) => env.DB.raw.prepare('SELECT * FROM srs_donations WHERE donor_id = ?').get(id);
const withdrawal = (env, id) => env.DB.raw.prepare('SELECT * FROM srs_donation_withdrawals WHERE donor_id = ?').get(id);
/** R2 里这个捐赠者某种侧文件的全部对象（每次上传一个新对象，迁移 0036）。 */
const sideObjects = (env, id, suffix) =>
  [...env.MEDIA.store.keys()].filter((k) => k.startsWith(`srs-donations/${id}.`) && k.endsWith(`.${suffix}`));
/** 行上当前附加文件 / 内容文件对象的键。 */
const extrasObject = (env, id) => extrasKey(id, row(env, id).extras_obj);
const contentObject = (env, id) => contentKey(id, row(env, id).content_obj);

async function feed(env, label = 'anki-rwkv', now = NOW) {
  const r = await call(env, 'POST', '/v1/admin/srs-donations/feeds', { body: { label }, headers: basic, now });
  expect(r.status).toBe(200);
  return r.data;
}

/** feed 链接 → 站内路径。 */
const pathOf = (url) => new URL(url).pathname;

describe('上传', () => {
  it('成功：流式写 R2、记行（只存 key 的哈希）、占捐赠池（不碰视频 / 普通池）、返回 updatedAt', async () => {
    const env = makeEnv();
    const d = donor(1);
    const bytes = apkg(100);
    const r = await put(env, d, bytes);
    expect(r.status).toBe(200);
    expect(r.data).toEqual({ donated: true, reviews: 1234, cards: 200, updatedAt: NOW, format: 'apkg', contentGen: 0 });
    // PUT 与 GET 同一形状：客户端上传完直接拿它当当前状态（BUG：PUT 曾不带计数，页面显示「捐出 0 次」）。
    expect((await withKey(env, 'GET', d)).data).toEqual(r.data);
    expect(env.MEDIA.lastPutWasStream).toBe(true);
    expect(env.MEDIA.store.get(donationKey(d.id)).bytes).toEqual(bytes);
    const rec = row(env, d.id);
    expect(rec).toMatchObject({ bytes: 100, reviews: 1234, cards: 200, app_version: '1.2.3+45', created_at: NOW, updated_at: NOW });
    expect(rec.key_hash).toBe(await donorKeyHash(d.key));
    expect(rec.key_hash).not.toContain(d.key);
    expect(donationBytes(env)).toBe(100);
    expect(otherPools(env)).toEqual({ bytes: 0, video_bytes: 0 });
  });

  it('Bearer key 大小写不敏感', async () => {
    const env = makeEnv();
    const d = { id: donor(2).id, key: 'AB'.repeat(32) };
    expect((await put(env, d, apkg())).status).toBe(200);
    expect((await withKey(env, 'GET', d, { key: 'ab'.repeat(32) })).data.donated).toBe(true);
  });

  it('校验：donorId / key / 长度 / 魔数 / 计数头', async () => {
    const env = makeEnv();
    const d = donor(3);
    expect((await put(env, d, apkg(), { id: 'A'.repeat(32) })).data.error).toBe('bad_donor_id');
    expect((await put(env, d, apkg(), { id: 'a'.repeat(31) })).data.error).toBe('bad_donor_id');
    expect((await put(env, d, apkg(), { key: 'z'.repeat(64) })).status).toBe(401);
    expect((await put(env, d, apkg(), { key: 'a'.repeat(63) })).data.error).toBe('bad_donor_key');
    expect((await put(env, d, apkg(), { length: null })).status).toBe(411);
    const big = await put(env, d, apkg(8), { length: SRS_DONATION_LIMITS.maxBytes + 1 });
    expect(big.status).toBe(413);
    const notZip = await put(env, d, new Uint8Array(64).fill(1));
    expect(notZip.status).toBe(415);
    expect(notZip.data.error).toBe('not_a_zip');
    expect((await put(env, d, apkg(), { reviews: '-1' })).data.error).toBe('bad_reviews');
    expect((await put(env, d, apkg(), { cards: null })).data.error).toBe('bad_cards');
    expect((await put(env, d, apkg(), { version: 'a b' })).data.error).toBe('bad_app_version');
    expect(row(env, d.id)).toBeUndefined();
    expect(env.MEDIA.store.size).toBe(0);
    expect(donationBytes(env)).toBe(0);
  });

  it('实际长度与声明不符：400 bad_length，归还配额，旧文件仍在', async () => {
    const env = makeEnv();
    const d = donor(4);
    const first = apkg(50, 1);
    expect((await put(env, d, first)).status).toBe(200);
    const bad = await put(env, d, apkg(40, 2), { length: 60 });
    expect(bad.status).toBe(400);
    expect(bad.data.error).toBe('bad_length');
    expect(env.MEDIA.store.get(donationKey(d.id)).bytes).toEqual(first);
    expect(donationBytes(env)).toBe(50);
    expect(row(env, d.id).bytes).toBe(50);
  });

  it('同一 donorId 重传覆盖：行与文件换新、配额按新大小、created_at 不变', async () => {
    const env = makeEnv();
    const d = donor(5);
    expect((await put(env, d, apkg(80, 1))).status).toBe(200);
    const r = await put(env, d, apkg(30, 2), { now: NOW + 10, reviews: '2000', cards: '300' });
    expect(r.data).toEqual({ donated: true, reviews: 2000, cards: 300, updatedAt: NOW + 10, format: 'apkg', contentGen: 0 });
    expect(env.MEDIA.store.get(donationKey(d.id)).bytes).toEqual(apkg(30, 2));
    expect(row(env, d.id)).toMatchObject({ bytes: 30, reviews: 2000, cards: 300, created_at: NOW, updated_at: NOW + 10 });
    expect(donationBytes(env)).toBe(30);
  });

  it('已有记录时换 key：403 donor_key_mismatch，不碰文件', async () => {
    const env = makeEnv();
    const d = donor(6);
    expect((await put(env, d, apkg(20, 1))).status).toBe(200);
    const other = { id: d.id, key: donor(99).key };
    const r = await put(env, other, apkg(20, 9));
    expect(r.status).toBe(403);
    expect(r.data.error).toBe('donor_key_mismatch');
    expect(env.MEDIA.store.get(donationKey(d.id)).bytes).toEqual(apkg(20, 1));
    expect((await withKey(env, 'GET', other)).status).toBe(403);
    expect((await withKey(env, 'DELETE', other)).status).toBe(403);
    expect(row(env, d.id)).toBeTruthy();
  });

  it('每 donorId 每小时 2 次', async () => {
    const env = makeEnv();
    const d = donor(7);
    expect((await put(env, d, apkg())).status).toBe(200);
    expect((await put(env, d, apkg())).status).toBe(200);
    const third = await put(env, d, apkg());
    expect(third.status).toBe(429);
    expect(third.data.error).toBe('rate_limited');
    expect((await put(env, d, apkg(), { now: NOW + HOUR })).status).toBe(200);
  });

  it('每 IP 每日字节额度：超了 429 upload_quota_daily', async () => {
    const env = makeEnv();
    const ip = '203.0.113.9';
    const half = SRS_DONATION_LIMITS.bytesPerIpDay / 2;
    // 只声明长度、不给够字节：额度按声明长度扣（传失败不退），不必真造 64 MiB。
    expect((await put(env, donor(8), apkg(8), { ip, length: half })).status).toBe(400);
    expect((await put(env, donor(9), apkg(8), { ip, length: half })).status).toBe(400);
    const r = await put(env, donor(10), apkg(8), { ip });
    expect(r.status).toBe(429);
    expect(r.data.error).toBe('upload_quota_daily');
    expect((await put(env, donor(10), apkg(8), { ip, now: NOW + DAY })).status).toBe(200);
    expect(donationBytes(env)).toBe(8);
  });

  it('捐赠池满了 507 donation_quota；视频池满了不挡捐赠', async () => {
    const env = makeEnv({ MEDIA_QUOTA_BYTES: '1000', DONATION_QUOTA_BYTES: '100' });
    env.DB.raw.prepare('UPDATE media_usage SET video_bytes = ?').run(poolQuota(env, 'video'));
    expect((await put(env, donor(11), apkg(60))).status).toBe(200);
    const r = await put(env, donor(12), apkg(60));
    expect(r.status).toBe(507);
    expect(r.data.error).toBe('donation_quota');
    expect(env.MEDIA.store.has(donationKey(donor(12).id))).toBe(false);
    expect(donationBytes(env)).toBe(60);
  });

  it('池接近满时重传：只预占多出的字节（不按新旧两份算），变小归还差额', async () => {
    const env = makeEnv({ MEDIA_QUOTA_BYTES: '1000', DONATION_QUOTA_BYTES: '100' });
    const d = donor(13);
    expect((await put(env, d, apkg(70, 1))).status).toBe(200);
    // 新旧合计 150 > 100，但净增 10：照收。
    expect((await put(env, d, apkg(80, 2))).status).toBe(200);
    expect(donationBytes(env)).toBe(80);
    expect(env.MEDIA.store.get(donationKey(d.id)).bytes).toEqual(apkg(80, 2));
    // 净增超出：507，旧文件与计数原样。
    const big = await put(env, d, apkg(130, 3), { now: NOW + HOUR });
    expect(big.status).toBe(507);
    expect(big.data.error).toBe('donation_quota');
    expect(env.MEDIA.store.get(donationKey(d.id)).bytes).toEqual(apkg(80, 2));
    expect(donationBytes(env)).toBe(80);
    // 变小：归还差额。
    expect((await put(env, d, apkg(20, 4), { now: NOW + HOUR })).status).toBe(200);
    expect(donationBytes(env)).toBe(20);
    expect(row(env, d.id).bytes).toBe(20);
  });

  it('重传长度不符失败：只退本次多占的，池里仍是旧文件大小', async () => {
    const env = makeEnv();
    const d = donor(14);
    expect((await put(env, d, apkg(50, 1))).status).toBe(200);
    expect((await put(env, d, apkg(40, 2), { length: 90 })).status).toBe(400);
    expect(donationBytes(env)).toBe(50);
  });
});

describe('.revlog 格式（迁移 0033）', () => {
  it('x-donation-format: revlog：首字节按 Dataset 字段 tag 校验、存 .revlog 键、状态带 format', async () => {
    const env = makeEnv();
    const d = donor(60);
    const bytes = revlog(90);
    const r = await put(env, d, bytes, { format: 'revlog' });
    expect(r.status).toBe(200);
    expect(r.data).toEqual({ donated: true, reviews: 1234, cards: 200, updatedAt: NOW, format: 'revlog', contentGen: 0 });
    expect(env.MEDIA.store.get(donationKey(d.id, 'revlog')).bytes).toEqual(bytes);
    expect(env.MEDIA.store.has(donationKey(d.id, 'apkg'))).toBe(false);
    expect(row(env, d.id)).toMatchObject({ format: 'revlog', bytes: 90 });
    expect((await withKey(env, 'GET', d)).data).toEqual(r.data);
    expect(donationBytes(env)).toBe(90);
    // 一个字节的数据集（只有 next_day_at 的 tag 也不够 varint，但首字节合法）照收：长度下限按格式算。
    for (const first of [0x12, 0x1a, 0x20]) {
      const b = revlog(8);
      b[0] = first;
      expect((await put(env, donor(61 + first), b, { format: 'revlog' })).status).toBe(200);
    }
  });

  it('校验：未知格式 400 bad_format；revlog 首字节不对 415 not_a_revlog；zip 当 revlog 传也拒', async () => {
    const env = makeEnv();
    const d = donor(70);
    expect((await put(env, d, revlog(), { format: 'csv' })).data.error).toBe('bad_format');
    const bad = revlog();
    bad[0] = 0x08;
    expect((await put(env, d, bad, { format: 'revlog' })).status).toBe(415);
    expect((await put(env, d, apkg(), { format: 'revlog', now: NOW + 2 * HOUR })).data.error).toBe('not_a_revlog');
    expect(row(env, d.id)).toBeUndefined();
    expect(donationBytes(env)).toBe(0);
  });

  it('旧格式捐赠用新格式重传：替换旧 .apkg（对象删掉）、配额按一份算、feed 与下载换成 .revlog', async () => {
    const env = makeEnv();
    const d = donor(80);
    expect((await put(env, d, apkg(100, 1))).status).toBe(200);
    expect((await withKey(env, 'GET', d)).data.format).toBe('apkg');
    const f = await feed(env);
    const r = await put(env, d, revlog(30), { format: 'revlog', now: NOW + 10, reviews: '1300' });
    expect(r.status).toBe(200);
    expect(r.data.format).toBe('revlog');
    expect(env.MEDIA.store.has(donationKey(d.id, 'apkg'))).toBe(false);
    expect(env.MEDIA.store.get(donationKey(d.id, 'revlog')).bytes).toEqual(revlog(30));
    expect(row(env, d.id)).toMatchObject({ format: 'revlog', bytes: 30, reviews: 1300, created_at: NOW, updated_at: NOW + 10 });
    expect(donationBytes(env)).toBe(30);

    const m = await call(env, 'GET', pathOf(f.url), { now: NOW + 20 });
    expect(m.data.files).toEqual([{
      donorId: d.id, format: 'revlog', reviews: 1300, cards: 200, bytes: 30, updatedAt: NOW + 10,
      etag: `"${NOW + 10}-30"`, url: `${f.url}${d.id}.revlog`,
    }]);
    const dl = await call(env, 'GET', pathOf(`${f.url}${d.id}.revlog`), { now: NOW + 20 });
    expect(dl.status).toBe(200);
    expect(dl.res.headers.get('Content-Disposition')).toBe(`attachment; filename="${d.id}.revlog"`);
    // 旧扩展名不再给文件。
    expect((await call(env, 'GET', pathOf(`${f.url}${d.id}.apkg`), { now: NOW + 20 })).status).toBe(404);

    const s = await call(env, 'GET', '/v1/admin/srs-donations', { headers: basic, now: NOW + 30 });
    expect(s.data.formats).toEqual({ apkg: 0, revlog: 1 });

    // 撤回删的是 .revlog 对象、整份归还。
    expect((await withKey(env, 'DELETE', d, { now: NOW + 40 })).status).toBe(200);
    expect(env.MEDIA.store.has(donationKey(d.id, 'revlog'))).toBe(false);
    expect(donationBytes(env)).toBe(0);
  });

  it('旧客户端（不带格式头）在过渡期仍按 .apkg 收', async () => {
    const env = makeEnv();
    const d = donor(90);
    const r = await put(env, d, apkg(50));
    expect(r.status).toBe(200);
    expect(r.data.format).toBe('apkg');
    expect(env.MEDIA.store.get(donationKey(d.id, 'apkg')).bytes).toEqual(apkg(50));
    expect(donationKey(d.id)).toBe(donationKey(d.id, 'apkg'));
  });
});

/** gzip 魔数开头的假附加文件。 */
function extrasBody(n = 40, fill = 9) {
  const b = new Uint8Array(n).fill(fill);
  b.set([0x1f, 0x8b], 0);
  return b;
}

function putExtras(env, d, bytes, revlogUpdatedAt, opts = {}) {
  const headers = {
    Authorization: `Bearer ${opts.key ?? d.key}`,
    'Content-Type': 'application/gzip',
    'CF-Connecting-IP': opts.ip ?? nextIp(),
    'Content-Length': String(bytes.length),
    'x-donation-revlog-updated-at': revlogUpdatedAt === null ? null : String(revlogUpdatedAt),
  };
  for (const [k, v] of Object.entries(headers)) if (v === null) delete headers[k];
  return call(env, 'PUT', `/v1/srs-donations/${d.id}/extras`, { body: bytes, headers, now: opts.now ?? NOW });
}

describe('附加文件（迁移 0034）', () => {
  it('对齐当前 .revlog 上传：存第二个对象、状态与 feed 带 extras、计入配额池、下载可取', async () => {
    const env = makeEnv();
    const d = donor(100);
    expect((await put(env, d, revlog(50), { format: 'revlog' })).status).toBe(200);
    const body = extrasBody(40);
    const r = await putExtras(env, d, body, NOW, { now: NOW + 5 });
    expect(r.status).toBe(200);
    expect(r.data).toEqual({
      donated: true, reviews: 1234, cards: 200, updatedAt: NOW, format: 'revlog', contentGen: 0, extrasBytes: 40,
      extrasUpdatedAt: NOW + 5,
    });
    expect(row(env, d.id).extras_obj).toMatch(/^[0-9a-f]{16}$/);
    expect(extrasObject(env, d.id)).toBe(`srs-donations/${d.id}.${row(env, d.id).extras_obj}.extras.json.gz`);
    expect(env.MEDIA.store.get(extrasObject(env, d.id)).bytes).toEqual(body);
    expect(sideObjects(env, d.id, 'extras.json.gz')).toHaveLength(1);
    // 迁移前的行（extras_obj 为 NULL）仍在旧键上。
    expect(extrasKey(d.id)).toBe(`srs-donations/${d.id}.extras.json.gz`);
    expect((await withKey(env, 'GET', d)).data).toEqual(r.data);
    expect(donationBytes(env)).toBe(90);

    const f = await feed(env);
    const m = await call(env, 'GET', pathOf(f.url), { now: NOW + 10 });
    expect(m.data.files).toEqual([{
      donorId: d.id, format: 'revlog', reviews: 1234, cards: 200, bytes: 50, updatedAt: NOW, etag: `"${NOW}-50"`,
      url: `${f.url}${d.id}.revlog`, extrasUrl: `${f.url}${d.id}.extras.json.gz`, extrasBytes: 40,
      extrasEtag: `"x${NOW + 5}-40"`,
    }]);
    const dl = await call(env, 'GET', pathOf(m.data.files[0].extrasUrl), { now: NOW + 10 });
    expect(dl.status).toBe(200);
    expect(dl.res.headers.get('Content-Disposition')).toBe(`attachment; filename="${d.id}.extras.json.gz"`);
    expect(dl.res.headers.get('ETag')).toBe(`"x${NOW + 5}-40"`);
    const again = await call(env, 'GET', pathOf(m.data.files[0].extrasUrl), {
      headers: { 'If-None-Match': `"x${NOW + 5}-40"` }, now: NOW + 10,
    });
    expect(again.status).toBe(304);
    // 管理统计照旧（只按捐赠文件算）。
    const s = await call(env, 'GET', '/v1/admin/srs-donations', { headers: basic, now: NOW + 10 });
    expect(s.data).toMatchObject({ donors: 1, bytes: 50, formats: { apkg: 0, revlog: 1 } });
  });

  it('没有附加文件：状态 / feed 不带 extras 字段，下载 404（旧客户端照常）', async () => {
    const env = makeEnv();
    const d = donor(101);
    expect((await put(env, d, revlog(20), { format: 'revlog' })).status).toBe(200);
    const st = (await withKey(env, 'GET', d)).data;
    expect(st).not.toHaveProperty('extrasUpdatedAt');
    const f = await feed(env);
    const m = await call(env, 'GET', pathOf(f.url), { now: NOW + 1 });
    expect(m.data.files[0]).not.toHaveProperty('extrasUrl');
    expect((await call(env, 'GET', pathOf(`${f.url}${d.id}.extras.json.gz`), { now: NOW + 1 })).status).toBe(404);
  });

  it('校验：没有 .revlog / 旧 apkg 409 no_revlog；updatedAt 对不上 409 revlog_changed；非 gzip 415；缺头 400；别人的 key 403', async () => {
    const env = makeEnv();
    const d = donor(102);
    expect((await putExtras(env, d, extrasBody(), NOW)).data.error).toBe('no_revlog');
    expect((await put(env, d, apkg(30))).status).toBe(200);
    expect((await putExtras(env, d, extrasBody(), NOW)).data.error).toBe('no_revlog');
    expect((await put(env, d, revlog(30), { format: 'revlog', now: NOW + 3 * HOUR })).status).toBe(200);
    expect((await putExtras(env, d, extrasBody(), NOW)).data.error).toBe('revlog_changed');
    const bad = extrasBody();
    bad[0] = 0x7b;
    const r415 = await putExtras(env, d, bad, NOW + 3 * HOUR);
    expect(r415.status).toBe(415);
    expect(r415.data.error).toBe('not_gzip');
    expect((await putExtras(env, d, extrasBody(), null)).data.error).toBe('bad_revlog_updated_at');
    expect((await putExtras(env, d, extrasBody(), NOW + 3 * HOUR, { key: donor(103).key })).status).toBe(403);
    expect(sideObjects(env, d.id, 'extras.json.gz')).toEqual([]);
    expect(row(env, d.id)).toMatchObject({ extras_bytes: null, extras_updated_at: null });
    expect(donationBytes(env)).toBe(30);
    // 其他方法 405。
    const g = await call(env, 'GET', `/v1/srs-donations/${d.id}/extras`, { headers: { Authorization: `Bearer ${d.key}` } });
    expect(g.status).toBe(405);
  });

  it('.revlog 重传：旧附加文件删掉、列清空、字节归还，状态不再带 extras（客户端补传新的）', async () => {
    const env = makeEnv();
    const d = donor(104);
    expect((await put(env, d, revlog(50), { format: 'revlog' })).status).toBe(200);
    expect((await putExtras(env, d, extrasBody(40), NOW)).status).toBe(200);
    expect(donationBytes(env)).toBe(90);
    const r = await put(env, d, revlog(60), { format: 'revlog', now: NOW + 3 * HOUR });
    expect(r.status).toBe(200);
    expect(r.data).not.toHaveProperty('extrasUpdatedAt');
    expect(sideObjects(env, d.id, 'extras.json.gz')).toEqual([]);
    expect(row(env, d.id)).toMatchObject({ bytes: 60, extras_bytes: null, extras_updated_at: null });
    expect(donationBytes(env)).toBe(60);
    // 补传对齐新 .revlog 的附加文件。
    const x = await putExtras(env, d, extrasBody(30), NOW + 3 * HOUR, { now: NOW + 3 * HOUR + 1 });
    expect(x.status).toBe(200);
    expect(x.data.extrasBytes).toBe(30);
    expect(donationBytes(env)).toBe(90);
    // 附加文件重传覆盖：池里按一份算。
    expect((await putExtras(env, d, extrasBody(10), NOW + 3 * HOUR, { now: NOW + 3 * HOUR + 2 })).status).toBe(200);
    expect(donationBytes(env)).toBe(70);
  });

  it('撤回：附加文件一并删掉、整份归还', async () => {
    const env = makeEnv();
    const d = donor(105);
    expect((await put(env, d, revlog(50), { format: 'revlog' })).status).toBe(200);
    expect((await putExtras(env, d, extrasBody(40), NOW)).status).toBe(200);
    expect((await withKey(env, 'DELETE', d, { now: NOW + 1 })).status).toBe(200);
    expect(sideObjects(env, d.id, 'extras.json.gz')).toEqual([]);
    expect(env.MEDIA.store.has(donationKey(d.id, 'revlog'))).toBe(false);
    expect(donationBytes(env)).toBe(0);
    expect(otherPools(env)).toEqual({ bytes: 0, video_bytes: 0 });
  });
});

/** age 魔数开头的假内容密文（ASCII，便于按文本比对）。 */
function contentBody(n = 60, fill = 0x41) {
  const b = new Uint8Array(n).fill(fill);
  b.set(new TextEncoder().encode('age-encryption.org/v1').slice(0, n), 0);
  return b;
}

/** 内容上传；`x-donation-content-gen` 默认取此刻行上的代号（客户端取自最近的状态响应），opts.gen 覆盖（null = 不带）。 */
function putContent(env, d, bytes, revlogUpdatedAt, opts = {}) {
  const gen = 'gen' in opts ? opts.gen : (row(env, d.id)?.content_gen ?? 0);
  const headers = {
    Authorization: `Bearer ${opts.key ?? d.key}`,
    'Content-Type': 'application/octet-stream',
    'CF-Connecting-IP': opts.ip ?? nextIp(),
    'Content-Length': String(bytes.length),
    'x-donation-revlog-updated-at': revlogUpdatedAt === null ? null : String(revlogUpdatedAt),
    'x-donation-content-gen': gen === null ? null : String(gen),
  };
  for (const [k, v] of Object.entries(headers)) if (v === null) delete headers[k];
  return call(env, 'PUT', `/v1/srs-donations/${d.id}/content`, { body: bytes, headers, now: opts.now ?? NOW });
}

const adminContent = (env, path = '', opts = {}) =>
  call(env, 'GET', `/v1/admin/srs-donations/content${path}`, { headers: { ...basic, ...(opts.headers || {}) }, now: opts.now ?? NOW + 10 });

describe('内容文件（迁移 0035）', () => {
  it('对齐 .revlog 上传：存第三个对象、状态带 content*、占池；feed 清单与下载都不认它', async () => {
    const env = makeEnv();
    const d = donor(200);
    expect((await put(env, d, revlog(50), { format: 'revlog' })).status).toBe(200);
    const body = contentBody(60);
    const r = await putContent(env, d, body, NOW, { now: NOW + 5 });
    expect(r.status).toBe(200);
    expect(r.data).toEqual({
      donated: true, reviews: 1234, cards: 200, updatedAt: NOW, format: 'revlog', contentGen: 0, contentBytes: 60,
      contentUpdatedAt: NOW + 5,
    });
    expect(contentKey(d.id)).toBe(`srs-donations/${d.id}.content.age`);
    expect(env.MEDIA.store.get(contentObject(env, d.id)).bytes).toEqual(body);
    expect(sideObjects(env, d.id, 'content.age')).toHaveLength(1);
    expect(donationBytes(env)).toBe(110);
    expect((await withKey(env, 'GET', d, { now: NOW + 6 })).data).toMatchObject({ contentBytes: 60, contentUpdatedAt: NOW + 5 });
    // feed：清单不带 content 字段，.content.age 下载 404，且不污染 .revlog 的 etag / 字节。
    const f = await feed(env);
    const m = await call(env, 'GET', pathOf(f.url), { now: NOW + 10 });
    expect(m.data.files).toHaveLength(1);
    expect(JSON.stringify(m.data)).not.toContain('content');
    expect((await call(env, 'GET', pathOf(`${f.url}${d.id}.content.age`), { now: NOW + 10 })).status).toBe(404);
    expect((await call(env, 'GET', pathOf(`${f.url}content.age`), { now: NOW + 10 })).status).toBe(404);
    // 管理统计带内容份数；附加文件与内容文件互不影响。
    expect((await putExtras(env, d, extrasBody(40), NOW, { now: NOW + 7 })).data).toMatchObject({
      extrasBytes: 40, contentBytes: 60,
    });
    const s = await call(env, 'GET', '/v1/admin/srs-donations', { headers: basic, now: NOW + 10 });
    expect(s.data.content).toEqual({ donors: 1, bytes: 60 });
  });

  it('校验：魔数 415 not_age、缺头 400、对不上 409、无 .revlog 409、换 key 403、过大 413、缺长度 411', async () => {
    const env = makeEnv();
    const d = donor(201);
    expect((await putContent(env, d, contentBody(), NOW)).data.error).toBe('no_revlog');
    await put(env, d, apkg(50));
    expect((await putContent(env, d, contentBody(), NOW)).data.error).toBe('no_revlog');
    await put(env, d, revlog(50), { format: 'revlog', now: NOW + 3 * HOUR });
    const t = NOW + 3 * HOUR;
    expect((await putContent(env, d, contentBody(), NOW, { now: t })).data.error).toBe('revlog_changed');
    const bad = contentBody();
    bad[0] = 0x42;
    expect((await putContent(env, d, bad, t, { now: t })).data.error).toBe('not_age');
    expect((await putContent(env, d, extrasBody(60), t, { now: t })).data.error).toBe('not_age');
    expect((await putContent(env, d, contentBody(), null, { now: t })).data.error).toBe('bad_revlog_updated_at');
    expect((await putContent(env, d, contentBody(), t, { now: t, gen: null })).data.error).toBe('bad_content_gen');
    expect((await putContent(env, d, contentBody(), t, { now: t, key: donor(202).key })).status).toBe(403);
    expect((await putContent(env, d, contentBody(10), t, { now: t })).status).toBe(413);
    expect((await call(env, 'PUT', `/v1/srs-donations/${d.id}/content`, {
      body: contentBody(), now: t, headers: { Authorization: `Bearer ${d.key}`, 'x-donation-revlog-updated-at': String(t) },
    })).status).toBe(411);
    expect((await call(env, 'GET', `/v1/srs-donations/${d.id}/content`, { headers: { Authorization: `Bearer ${d.key}` }, now: t })).status).toBe(405);
    expect(sideObjects(env, d.id, 'content.age')).toEqual([]);
    expect(row(env, d.id)).toMatchObject({ content_bytes: null, content_updated_at: null });
    expect(donationBytes(env)).toBe(50);
  });

  it('限流（每 donorId 每小时 4 次）与配额池满 507，失败不留预占', async () => {
    const env = makeEnv();
    const d = donor(203);
    await put(env, d, revlog(50), { format: 'revlog' });
    for (let i = 0; i < SRS_DONATION_LIMITS.contentUploadsPerDonorHour; i++) {
      expect((await putContent(env, d, contentBody(30 + i), NOW, { now: NOW + 1 + i })).status).toBe(200);
    }
    const r = await putContent(env, d, contentBody(30), NOW, { now: NOW + 100 });
    expect(r.status).toBe(429);
    expect(r.data.error).toBe('rate_limited');
    const full = makeEnv({ DONATION_QUOTA_BYTES: '120' });
    const e = donor(204);
    await put(full, e, revlog(50), { format: 'revlog' });
    expect((await putContent(full, e, contentBody(100), NOW)).status).toBe(507);
    expect(donationBytes(full)).toBe(50);
    expect(sideObjects(full, e.id, 'content.age')).toEqual([]);
  });

  it('.revlog 重传：旧内容删掉、列清空、字节归还；撤回：内容一并删、整份归还', async () => {
    const env = makeEnv();
    const d = donor(205);
    await put(env, d, revlog(50), { format: 'revlog' });
    expect((await putContent(env, d, contentBody(60), NOW)).status).toBe(200);
    const r = await put(env, d, revlog(60), { format: 'revlog', now: NOW + 3 * HOUR });
    expect(r.data).not.toHaveProperty('contentUpdatedAt');
    expect(sideObjects(env, d.id, 'content.age')).toEqual([]);
    expect(row(env, d.id)).toMatchObject({ bytes: 60, content_bytes: null, content_updated_at: null });
    expect(donationBytes(env)).toBe(60);
    expect((await putContent(env, d, contentBody(70), NOW + 3 * HOUR, { now: NOW + 3 * HOUR + 1 })).status).toBe(200);
    expect(donationBytes(env)).toBe(130);
    expect((await withKey(env, 'DELETE', d, { now: NOW + 4 * HOUR })).status).toBe(200);
    expect(sideObjects(env, d.id, 'content.age')).toEqual([]);
    expect(donationBytes(env)).toBe(0);
    expect(otherPools(env)).toEqual({ bytes: 0, video_bytes: 0 });
  });

  it('DELETE …/content：只删内容（.revlog / 附加文件不动）、字节归还、状态与管理端清单随即没有它；幂等；别人的 key 403', async () => {
    const env = makeEnv();
    const d = donor(206);
    await put(env, d, revlog(50), { format: 'revlog' });
    await putExtras(env, d, extrasBody(40), NOW, { now: NOW + 1 });
    await putContent(env, d, contentBody(60), NOW, { now: NOW + 2 });
    expect(donationBytes(env)).toBe(150);
    const del = (opts = {}) => call(env, 'DELETE', `/v1/srs-donations/${d.id}/content`, {
      headers: { Authorization: `Bearer ${opts.key ?? d.key}` }, now: opts.now ?? NOW + 3,
    });
    expect((await del({ key: donor(207).key })).status).toBe(403);
    expect(sideObjects(env, d.id, 'content.age')).toHaveLength(1);
    const r = await del();
    expect(r.status).toBe(200);
    expect(r.data).toEqual({
      donated: true, reviews: 1234, cards: 200, updatedAt: NOW, format: 'revlog', contentGen: 1, extrasBytes: 40,
      extrasUpdatedAt: NOW + 1,
    });
    expect(sideObjects(env, d.id, 'content.age')).toEqual([]);
    expect(sideObjects(env, d.id, 'extras.json.gz')).toHaveLength(1);
    expect(env.MEDIA.store.has(donationKey(d.id, 'revlog'))).toBe(true);
    expect(row(env, d.id)).toMatchObject({ content_bytes: null, content_updated_at: null, content_obj: null, content_gen: 1, extras_bytes: 40 });
    expect(donationBytes(env)).toBe(90);
    expect((await withKey(env, 'GET', d, { now: NOW + 4 })).data).not.toHaveProperty('contentUpdatedAt');
    const m = await adminContent(env);
    expect(m.data.files).toEqual([]);
    expect(m.data.withdrawn).toEqual([]);
    expect((await adminContent(env, `/${d.id}`)).status).toBe(404);
    // 幂等：再删一次照样 200、池不变；之后还能再传。
    expect((await del({ now: NOW + 5 })).data).toMatchObject({ donated: true, extrasBytes: 40 });
    expect(donationBytes(env)).toBe(90);
    expect((await putContent(env, d, contentBody(70), NOW, { now: NOW + 6 })).data).toMatchObject({ contentBytes: 70 });
    // 没有捐赠记录：{donated: false}；其他方法 405；坏 donorId 400。
    const e = donor(208);
    expect((await call(env, 'DELETE', `/v1/srs-donations/${e.id}/content`, { headers: { Authorization: `Bearer ${e.key}` }, now: NOW })).data)
      .toEqual({ donated: false });
    expect((await call(env, 'DELETE', `/v1/srs-donations/${d.id}/extras`, { headers: { Authorization: `Bearer ${d.key}` }, now: NOW })).status).toBe(405);
    expect((await call(env, 'DELETE', '/v1/srs-donations/xyz/content', { headers: { Authorization: `Bearer ${d.key}` }, now: NOW })).status).toBe(400);
    expect(otherPools(env)).toEqual({ bytes: 0, video_bytes: 0 });
  });

  it('管理端：清单（Basic）、逐个下载（ETag 304）、撤回出现在 withdrawn；无凭据 401、无内容 404', async () => {
    const env = makeEnv();
    const a = donor(210);
    const b = donor(211);
    const c = donor(212);
    await put(env, a, revlog(50), { format: 'revlog' });
    await put(env, b, revlog(50), { format: 'revlog' });
    await put(env, c, revlog(50), { format: 'revlog' });
    await putContent(env, a, contentBody(60, 0x41), NOW, { now: NOW + 1 });
    await putContent(env, b, contentBody(70, 0x42), NOW, { now: NOW + 2 });
    await withKey(env, 'DELETE', c, { now: NOW + 3 });
    expect((await call(env, 'GET', '/v1/admin/srs-donations/content', { now: NOW + 10 })).status).toBe(401);
    const m = await adminContent(env);
    expect(m.status).toBe(200);
    expect(m.data.format).toBe('fushi-srs-donation-content');
    const revlogOf = (id) => ({ bytes: 50, updatedAt: NOW, etag: `"${NOW}-50"`, path: `/v1/admin/srs-donations/content/${id}/revlog` });
    expect(m.data.files).toEqual([
      {
        donorId: a.id, bytes: 60, updatedAt: NOW + 1, revlogUpdatedAt: NOW, etag: `"c${NOW + 1}-60"`,
        path: `/v1/admin/srs-donations/content/${a.id}`, revlog: revlogOf(a.id), extras: null,
      },
      {
        donorId: b.id, bytes: 70, updatedAt: NOW + 2, revlogUpdatedAt: NOW, etag: `"c${NOW + 2}-70"`,
        path: `/v1/admin/srs-donations/content/${b.id}`, revlog: revlogOf(b.id), extras: null,
      },
    ]);
    // 对齐的 .revlog 与附加文件也能经管理端取（Basic），ETag 与 feed 同一套；没有附加文件 404。
    const rv = await adminContent(env, `/${a.id}/revlog`);
    expect(rv.status).toBe(200);
    expect(rv.res.headers.get('ETag')).toBe(`"${NOW}-50"`);
    expect(rv.res.headers.get('Content-Disposition')).toBe(`attachment; filename="${a.id}.revlog"`);
    expect((await adminContent(env, `/${a.id}/extras`)).status).toBe(404);
    await putExtras(env, a, extrasBody(40), NOW, { now: NOW + 4 });
    expect((await adminContent(env)).data.files[0].extras).toEqual({
      bytes: 40, updatedAt: NOW + 4, etag: `"x${NOW + 4}-40"`, path: `/v1/admin/srs-donations/content/${a.id}/extras`,
    });
    expect((await adminContent(env, `/${a.id}/extras`)).status).toBe(200);
    expect((await call(env, 'GET', `/v1/admin/srs-donations/content/${a.id}/revlog`, { now: NOW + 10 })).status).toBe(401);
    // 没有内容密文的捐赠者：管理端不给它的 .revlog（这条路不是第二个 feed）。
    expect((await adminContent(env, `/${c.id}/revlog`)).status).toBe(404);
    expect(m.data.withdrawn).toEqual([{ donorId: c.id, withdrawnAt: NOW + 3 }]);
    const dl = await adminContent(env, `/${b.id}`);
    expect(dl.status).toBe(200);
    expect(dl.data).toBe(new TextDecoder().decode(contentBody(70, 0x42)));
    expect(dl.res.headers.get('Content-Disposition')).toBe(`attachment; filename="${b.id}.content.age"`);
    expect((await adminContent(env, `/${b.id}`, { headers: { 'If-None-Match': `"c${NOW + 2}-70"` } })).status).toBe(304);
    expect((await adminContent(env, `/${c.id}`)).status).toBe(404);
    expect((await adminContent(env, `/${donor(213).id}`)).status).toBe(404);
    expect((await call(env, 'GET', `/v1/admin/srs-donations/content/${a.id}`, { now: NOW + 10 })).status).toBe(401);
  });
});

/**
 * 让 R2 写某种侧文件时「对象已写好、还没返回」停在那里，直到测试放行：复现「上传已写对象、还没提交行」这一刻与别的请求交错。
 * 返回 {written: 对象写好时 resolve, release()}。
 */
function holdSidePut(env, suffix) {
  const put = env.MEDIA.put.bind(env.MEDIA);
  let release;
  const gate = new Promise((r) => { release = r; });
  let written;
  const writtenP = new Promise((r) => { written = r; });
  env.MEDIA.put = async (key, body, opts) => {
    await put(key, body, opts);
    if (key.endsWith(`.${suffix}`)) {
      written(key);
      await gate;
    }
  };
  return { written: writtenP, release: () => release() };
}

describe('内容文件与撤回交错（迁移 0036）', () => {
  const del = (env, d, now) => call(env, 'DELETE', `/v1/srs-donations/${d.id}/content`, {
    headers: { Authorization: `Bearer ${d.key}` }, now,
  });

  it('首次上传在途（已写对象、未提交）→ 关掉词与查词数据 → 上传提交：409 content_revoked，什么都不留', async () => {
    const env = makeEnv();
    const d = donor(300);
    await put(env, d, revlog(50), { format: 'revlog' });
    const hold = holdSidePut(env, 'content.age');
    const upload = putContent(env, d, contentBody(60), NOW, { now: NOW + 1 });
    await hold.written;
    const r = await del(env, d, NOW + 2);
    expect(r.status).toBe(200);
    expect(r.data.contentGen).toBe(1);
    hold.release();
    const u = await upload;
    expect(u.status).toBe(409);
    expect(u.data.error).toBe('content_revoked');
    expect(sideObjects(env, d.id, 'content.age')).toEqual([]);
    expect(row(env, d.id)).toMatchObject({ content_bytes: null, content_updated_at: null, content_obj: null, content_gen: 1 });
    expect(donationBytes(env)).toBe(50);
    expect((await adminContent(env)).data.files).toEqual([]);
  });

  it('已有内容、重传在途 → 关掉 → 重传提交：旧的与在途的都删掉，池只剩 .revlog', async () => {
    const env = makeEnv();
    const d = donor(301);
    await put(env, d, revlog(50), { format: 'revlog' });
    expect((await putContent(env, d, contentBody(60), NOW, { now: NOW + 1 })).status).toBe(200);
    expect(donationBytes(env)).toBe(110);
    const hold = holdSidePut(env, 'content.age');
    const upload = putContent(env, d, contentBody(70), NOW, { now: NOW + 2 });
    await hold.written;
    expect(sideObjects(env, d.id, 'content.age')).toHaveLength(2);
    expect((await del(env, d, NOW + 3)).status).toBe(200);
    hold.release();
    expect((await upload).data.error).toBe('content_revoked');
    expect(sideObjects(env, d.id, 'content.age')).toEqual([]);
    expect(row(env, d.id)).toMatchObject({ content_bytes: null, content_obj: null });
    expect(donationBytes(env)).toBe(50);
  });

  it('关掉之后才到的上传（带着关掉之前的代号）：写对象之前就 409，内容不回来', async () => {
    const env = makeEnv();
    const d = donor(302);
    await put(env, d, revlog(50), { format: 'revlog' });
    expect((await del(env, d, NOW + 1)).data.contentGen).toBe(1);
    const late = await putContent(env, d, contentBody(60), NOW, { now: NOW + 2, gen: 0 });
    expect(late.status).toBe(409);
    expect(late.data.error).toBe('content_revoked');
    expect(sideObjects(env, d.id, 'content.age')).toEqual([]);
    expect(donationBytes(env)).toBe(50);
    // 用户又打开（客户端拿到的是新代号）：照常上传。
    expect((await putContent(env, d, contentBody(60), NOW, { now: NOW + 3, gen: 1 })).data).toMatchObject({
      contentBytes: 60, contentGen: 1,
    });
  });

  it('同一侧文件两次上传交错：先提交的留下，后提交的 409 side_changed 且只删它自己写的', async () => {
    const env = makeEnv();
    const d = donor(303);
    await put(env, d, revlog(50), { format: 'revlog' });
    // 两次都写好对象、都还没提交（两边读到的当前对象都是空），然后先放第一次、再放第二次。
    const gates = [];
    const written = [];
    const realPut = env.MEDIA.put.bind(env.MEDIA);
    env.MEDIA.put = async (key, body, opts) => {
      await realPut(key, body, opts);
      if (!key.endsWith('.extras.json.gz')) return;
      await new Promise((r) => {
        gates.push(r);
        written.push(key);
      });
    };
    const first = putExtras(env, d, extrasBody(40), NOW, { now: NOW + 1 });
    await vi.waitFor(() => expect(written).toHaveLength(1));
    const second = putExtras(env, d, extrasBody(30), NOW, { now: NOW + 2 });
    await vi.waitFor(() => expect(written).toHaveLength(2));
    gates[0]();
    const a = await first;
    gates[1]();
    const b = await second;
    expect(a.status).toBe(200);
    expect(b.status).toBe(409);
    expect(b.data.error).toBe('side_changed');
    expect(sideObjects(env, d.id, 'extras.json.gz')).toEqual([extrasObject(env, d.id)]);
    expect(env.MEDIA.store.get(extrasObject(env, d.id)).bytes).toEqual(extrasBody(40));
    expect(donationBytes(env)).toBe(90);
  });

  it('.revlog 重传与在途内容上传交错：在途的 409 revlog_changed，旧内容与在途对象都不留', async () => {
    const env = makeEnv();
    const d = donor(304);
    await put(env, d, revlog(50), { format: 'revlog' });
    expect((await putContent(env, d, contentBody(60), NOW, { now: NOW + 1 })).status).toBe(200);
    const hold = holdSidePut(env, 'content.age');
    const upload = putContent(env, d, contentBody(70), NOW, { now: NOW + 2 });
    await hold.written;
    expect((await put(env, d, revlog(55), { format: 'revlog', now: NOW + 3 * HOUR })).status).toBe(200);
    hold.release();
    expect((await upload).data.error).toBe('revlog_changed');
    expect(sideObjects(env, d.id, 'content.age')).toEqual([]);
    expect(donationBytes(env)).toBe(55);
  });
});

describe('scripts/srs_content_pull.mjs', () => {
  const A = 'a'.repeat(32);
  const B = 'b'.repeat(32);
  const C = 'c'.repeat(32);

  it('parseArgs 默认目录与 --out / --base', () => {
    expect(pullArgs([]).out).toBe('D:\\fushi-train\\data\\donations');
    expect(pullArgs(['--out', 'x', '--base', 'https://h.test/'])).toEqual({ out: 'x', base: 'https://h.test' });
    expect(() => pullArgs(['--out'])).toThrow(/needs a value/);
    expect(() => pullArgs(['--nope'])).toThrow(/unknown/);
  });

  it('planSync：每样文件按 etag 增量；撤回 / 清单里没有的整个删；服务端没附加文件了删本地的', () => {
    const f = (donorId, n, extras) => ({
      donorId, etag: `"c${n}"`, revlog: { etag: `"r${n}"` }, extras: extras ? { etag: `"x${n}"` } : null,
    });
    const manifest = { files: [f(A, 1, true), f(B, 2, false)], withdrawn: [{ donorId: C }] };
    const all = ['revlog', 'extras', 'content'];
    // A 全都没变；B 的内容变了、本地还留着旧附加文件；C 撤回。
    expect(planSync(
      manifest,
      { [A]: { revlog: '"r1"', extras: '"x1"', content: '"c1"' }, [B]: { revlog: '"r2"', extras: '"old"', content: '"old"' }, [C]: { content: '"9"' } },
      { [A]: all, [B]: all, [C]: ['content'] },
    )).toEqual({ download: [{ donorId: B, parts: ['content'], dropExtras: true }], remove: [C] });
    // 旧版状态（donorId → 内容 etag 字符串）照读：内容 etag 对得上、本地也有（含 meta）的不重下，其余照下。
    expect(planSync(manifest, { [A]: '"c1"' }, { [A]: ['content'] })).toEqual({
      download: [{ donorId: A, parts: ['revlog', 'extras'], dropExtras: false }, { donorId: B, parts: ['revlog', 'content'], dropExtras: false }],
      remove: [],
    });
    // 本地有而清单里没有（关掉了「词与查词数据」）：整个删。
    expect(planSync({ files: [] }, {}, { [A]: [] }).remove).toEqual([A]);
  });

  it('端到端（对真 Worker）：三样文件与 meta、增量、.revlog 换新、撤回与删内容都清掉本地全部文件', async () => {
    const env = makeEnv();
    const a = donor(220);
    const b = donor(221);
    const c = donor(222);
    for (const [d, n] of [[a, 60], [b, 70], [c, 80]]) {
      await put(env, d, revlog(50, n % 7), { format: 'revlog' });
      await putContent(env, d, contentBody(n, 0x41 + n % 7), NOW, { now: NOW + 1 });
    }
    await putExtras(env, a, extrasBody(40), NOW, { now: NOW + 2 });
    const hits = [];
    let now = NOW + 10;
    // 直接调 Worker 拿原始字节（附加文件是二进制 gzip，不能过 call() 的文本解码）。
    const fetchFn = async (url, init) => {
      const u = new URL(url);
      hits.push(u.pathname);
      const realNow = Date.now;
      Date.now = () => now;
      try {
        return await worker.fetch(new Request(`https://rank.example.com${u.pathname}`, { headers: init.headers }), env);
      } finally {
        Date.now = realNow;
      }
    };
    const out = mkdtempSync(join(tmpdir(), 'srs-pull-'));
    const read = (name) => new Uint8Array(readFileSync(join(out, name)));
    const meta = (name) => JSON.parse(readFileSync(join(out, name), 'utf8'));
    const filesOf = (id) => readdirSync(out).filter((n) => n.startsWith(id)).sort();
    try {
      const auth = basic.Authorization;
      const r1 = await pullContent({ out, base: 'https://x.test', auth, fetchFn });
      expect(r1).toMatchObject({ downloaded: [a.id, b.id, c.id], removed: [], failed: [], unchanged: 0 });
      expect(filesOf(a.id)).toEqual([
        `${a.id}.content.age`, `${a.id}.content.meta.json`, `${a.id}.extras.json.gz`, `${a.id}.revlog`, `${a.id}.revlog.meta.json`,
      ]);
      expect(filesOf(b.id)).toEqual([`${b.id}.content.age`, `${b.id}.content.meta.json`, `${b.id}.revlog`, `${b.id}.revlog.meta.json`]);
      expect(read(`${a.id}.content.age`)).toEqual(contentBody(60, 0x41 + 60 % 7));
      expect(read(`${a.id}.revlog`)).toEqual(revlog(50, 60 % 7));
      expect(read(`${a.id}.extras.json.gz`)).toEqual(extrasBody(40));
      expect(meta(`${a.id}.content.meta.json`)).toEqual({ updatedAt: NOW + 1, revlogUpdatedAt: NOW });
      expect(meta(`${a.id}.revlog.meta.json`)).toEqual({ updatedAt: NOW });
      hits.length = 0;
      const r2 = await pullContent({ out, base: 'https://x.test', auth, fetchFn });
      expect(r2).toMatchObject({ downloaded: [], removed: [], unchanged: 3 });
      expect(hits).toEqual(['/v1/admin/srs-donations/content']);

      // b 撤回；c 关掉「词与查词数据」（DELETE …/content）→ 两者本地文件全删。
      // a 重传 .revlog（旧附加文件 / 内容作废）后补传新内容、还没补传附加文件 → 重下 .revlog 与内容、本地旧附加文件删掉。
      await withKey(env, 'DELETE', b, { now: NOW + 5 });
      expect((await call(env, 'DELETE', `/v1/srs-donations/${c.id}/content`, { headers: { Authorization: `Bearer ${c.key}` }, now: NOW + 5 })).status).toBe(200);
      const t = NOW + 3 * HOUR;
      await put(env, a, revlog(55, 3), { format: 'revlog', now: t });
      await putContent(env, a, contentBody(90, 0x50), t, { now: t + 1 });
      now = t + 10;
      const r3 = await pullContent({ out, base: 'https://x.test', auth, fetchFn });
      expect(r3).toMatchObject({ downloaded: [a.id], removed: [b.id, c.id], failed: [] });
      expect(filesOf(b.id)).toEqual([]);
      expect(filesOf(c.id)).toEqual([]);
      expect(filesOf(a.id)).toEqual([`${a.id}.content.age`, `${a.id}.content.meta.json`, `${a.id}.revlog`, `${a.id}.revlog.meta.json`]);
      expect(read(`${a.id}.revlog`)).toEqual(revlog(55, 3));
      expect(read(`${a.id}.content.age`)).toEqual(contentBody(90, 0x50));
      expect(meta(`${a.id}.revlog.meta.json`)).toEqual({ updatedAt: t });
      expect(meta(`${a.id}.content.meta.json`)).toEqual({ updatedAt: t + 1, revlogUpdatedAt: t });
      // 错误凭据：清单 401 直接抛。
      await expect(pullContent({ out, base: 'https://x.test', auth: 'Basic bad', fetchFn })).rejects.toThrow(/401/);
    } finally {
      rmSync(out, { recursive: true, force: true });
    }
  });

  it('清单与下载之间文件被换了（ETag 对不上）：这次不收、不写 meta，下次再拉', async () => {
    const env = makeEnv();
    const a = donor(230);
    await put(env, a, revlog(50), { format: 'revlog' });
    await putContent(env, a, contentBody(60), NOW, { now: NOW + 1 });
    const fetchFn = async (url, init) => {
      const u = new URL(url);
      const r = await worker.fetch(new Request(`https://rank.example.com${u.pathname}`, { headers: init.headers }), env);
      if (!u.pathname.endsWith('/content')) return r;
      // 清单说的是另一个版本的内容。
      const m = await r.json();
      m.files[0].etag = '"c0-60"';
      return new Response(JSON.stringify(m), { status: 200 });
    };
    const out = mkdtempSync(join(tmpdir(), 'srs-pull-'));
    try {
      const r = await pullContent({ out, base: 'https://x.test', auth: basic.Authorization, fetchFn });
      expect(r.failed).toEqual([a.id]);
      expect(existsSync(join(out, `${a.id}.content.age`))).toBe(false);
      expect(existsSync(join(out, `${a.id}.content.meta.json`))).toBe(false);
    } finally {
      rmSync(out, { recursive: true, force: true });
    }
  });
});

describe('查询与撤回', () => {
  it('GET：无记录 {donated:false}，有记录给统计', async () => {
    const env = makeEnv();
    const d = donor(20);
    expect((await withKey(env, 'GET', d)).data).toEqual({ donated: false });
    await put(env, d, apkg(), { reviews: '5000', cards: '700' });
    const r = await withKey(env, 'GET', d);
    expect(r.status).toBe(200);
    expect(r.data).toEqual({ donated: true, reviews: 5000, cards: 700, updatedAt: NOW, format: 'apkg', contentGen: 0 });
    expect(r.res.headers.get('Cache-Control')).toBe('no-store');
    expect((await call(env, 'GET', `/v1/srs-donations/${d.id}`, { now: NOW })).status).toBe(401);
  });

  it('DELETE：删 R2 与行、归还配额、写撤回记录；无记录幂等且不写撤回', async () => {
    const env = makeEnv();
    const d = donor(21);
    expect((await withKey(env, 'DELETE', d)).data).toEqual({ donated: false });
    expect(withdrawal(env, d.id)).toBeUndefined();
    await put(env, d, apkg(70));
    const r = await withKey(env, 'DELETE', d, { now: NOW + 5 });
    expect(r.status).toBe(200);
    expect(r.data).toEqual({ donated: false });
    expect(env.MEDIA.store.has(donationKey(d.id))).toBe(false);
    expect(row(env, d.id)).toBeUndefined();
    expect(donationBytes(env)).toBe(0);
    expect(withdrawal(env, d.id)).toEqual({ donor_id: d.id, withdrawn_at: NOW + 5 });
    expect((await withKey(env, 'DELETE', d)).status).toBe(200);
  });

  it('撤回后重新捐赠：撤回记录删掉（新文件在 feed 里取代它）；再撤一次重新记上', async () => {
    const env = makeEnv();
    const a = donor(22);
    const b = donor(23);
    await put(env, a, apkg());
    await put(env, b, apkg());
    await withKey(env, 'DELETE', a);
    await withKey(env, 'DELETE', b);
    expect(withdrawal(env, a.id)).toMatchObject({ withdrawn_at: NOW });
    await put(env, a, apkg(), { now: NOW + 2 * HOUR });
    expect(withdrawal(env, a.id)).toBeUndefined();
    await withKey(env, 'DELETE', a, { now: NOW + 3 * HOUR });
    expect(withdrawal(env, a.id)).toMatchObject({ withdrawn_at: NOW + 3 * HOUR });
    expect(withdrawal(env, b.id)).toMatchObject({ withdrawn_at: NOW });
  });
});

describe('feed', () => {
  it('管理接口要 Basic Auth', async () => {
    const env = makeEnv();
    const bad = { Authorization: `Basic ${btoa('admin:nope')}` };
    expect((await call(env, 'POST', '/v1/admin/srs-donations/feeds', { body: { label: 'x' }, now: NOW })).status).toBe(401);
    expect((await call(env, 'POST', '/v1/admin/srs-donations/feeds', { body: { label: 'x' }, headers: bad, now: NOW })).status)
      .toBe(401);
    expect((await call(env, 'DELETE', '/v1/admin/srs-donations/feeds/1', { now: NOW })).status).toBe(401);
    expect((await call(env, 'GET', '/v1/admin/srs-donations', { now: NOW })).status).toBe(401);
  });

  it('签发：token 64 位 hex、库里只存哈希；标签校验', async () => {
    const env = makeEnv();
    const f = await feed(env, 'anki-rwkv');
    expect(f).toMatchObject({ id: 1, label: 'anki-rwkv', createdAt: NOW });
    expect(f.token).toMatch(/^[0-9a-f]{64}$/);
    expect(f.url).toBe(`https://rank.example.com/d/srs-donations/${f.token}/`);
    const stored = env.DB.raw.prepare('SELECT * FROM srs_donation_feeds').get();
    expect(stored.token_hash).not.toBe(f.token);
    expect(stored.token_hash).toMatch(/^[0-9a-f]{64}$/);
    for (const label of [undefined, '', 'x'.repeat(65), 'a\nb', 42]) {
      const r = await call(env, 'POST', '/v1/admin/srs-donations/feeds', { body: { label }, headers: basic, now: NOW });
      expect(r.status).toBe(400);
    }
  });

  it('清单实时：新捐的立刻出现、重传换新 updatedAt、撤回立刻从 files 移到 withdrawn', async () => {
    const env = makeEnv();
    const a = donor(30);
    const b = donor(31);
    const gone = donor(32);
    await put(env, a, apkg(40, 1), { reviews: '1500' });
    await put(env, b, apkg(50, 2), { reviews: '2500' });
    await put(env, gone, apkg(10, 3));
    await withKey(env, 'DELETE', gone, { now: NOW + 1 });
    const f = await feed(env);

    const m1 = await call(env, 'GET', pathOf(f.url), { now: NOW + 2 });
    expect(m1.status).toBe(200);
    expect(m1.res.headers.get('Cache-Control')).toBe('no-store');
    expect(m1.data).toMatchObject({ format: 'fushi-srs-donation-feed', version: 1, withdrawnUrl: `${f.url}withdrawn.txt` });
    expect(m1.data.files.map((x) => x.donorId)).toEqual([a.id, b.id]);
    expect(m1.data.files[0]).toEqual({
      donorId: a.id, format: 'apkg', reviews: 1500, cards: 200, bytes: 40, updatedAt: NOW, etag: `"${NOW}-40"`, url: `${f.url}${a.id}.apkg`,
    });
    expect(m1.data.withdrawn).toEqual([{ donorId: gone.id, withdrawnAt: NOW + 1 }]);

    // 签发之后的变化照样出现在同一个链接里（不是快照）。
    const late = donor(33);
    await put(env, late, apkg(), { now: NOW + 3 });
    await put(env, a, apkg(44, 9), { now: NOW + 2 * HOUR, reviews: '1600' });
    await withKey(env, 'DELETE', b, { now: NOW + 2 * HOUR + 1 });
    const m2 = await call(env, 'GET', pathOf(f.url), { now: NOW + 3 * HOUR });
    expect(m2.data.files.map((x) => x.donorId)).toEqual([a.id, late.id]);
    expect(m2.data.files[0]).toMatchObject({ reviews: 1600, bytes: 44, updatedAt: NOW + 2 * HOUR });
    expect(m2.data.withdrawn.map((x) => x.donorId)).toEqual([b.id, gone.id]);

    const txt = await call(env, 'GET', pathOf(`${f.url}withdrawn.txt`), { now: NOW + 3 * HOUR });
    expect(txt.res.headers.get('Content-Type')).toMatch(/^text\/plain/);
    expect(txt.data).toBe(`${[b.id, gone.id].join('\n')}\n`);
  });

  it('ETag：清单没变 304、变了换 ETag；文件按 updatedAt-大小 304', async () => {
    const env = makeEnv();
    const a = donor(34);
    await put(env, a, apkg(40, 1));
    const f = await feed(env);
    const m1 = await call(env, 'GET', pathOf(f.url), { now: NOW + 1 });
    const etag = m1.res.headers.get('ETag');
    expect(etag).toMatch(/^"[0-9a-f]{32}"$/);
    const same = await call(env, 'GET', pathOf(f.url), { headers: { 'If-None-Match': etag }, now: NOW + 2 });
    expect(same.status).toBe(304);
    expect(same.res.headers.get('ETag')).toBe(etag);
    await put(env, donor(35), apkg(), { now: NOW + 3 });
    const changed = await call(env, 'GET', pathOf(f.url), { headers: { 'If-None-Match': etag }, now: NOW + 4 });
    expect(changed.status).toBe(200);
    expect(changed.res.headers.get('ETag')).not.toBe(etag);

    const file = await call(env, 'GET', pathOf(`${f.url}${a.id}.apkg`), { now: NOW + 5 });
    expect(file.status).toBe(200);
    expect(file.res.headers.get('Content-Type')).toBe('application/octet-stream');
    expect(file.res.headers.get('Content-Disposition')).toBe(`attachment; filename="${a.id}.apkg"`);
    expect(file.res.headers.get('ETag')).toBe(`"${NOW}-40"`);
    expect(new TextEncoder().encode(file.data)[0]).toBe(0x50);
    const fileSame = await call(env, 'GET', pathOf(`${f.url}${a.id}.apkg`), {
      headers: { 'If-None-Match': `W/"${NOW}-40"` }, now: NOW + 6,
    });
    expect(fileSame.status).toBe(304);
    await put(env, a, apkg(40, 2), { now: NOW + 2 * HOUR });
    const fileNew = await call(env, 'GET', pathOf(`${f.url}${a.id}.apkg`), {
      headers: { 'If-None-Match': `"${NOW}-40"` }, now: NOW + 2 * HOUR + 1,
    });
    expect(fileNew.status).toBe(200);
    expect(fileNew.res.headers.get('ETag')).toBe(`"${NOW + 2 * HOUR}-40"`);
  });

  it('已撤回 / 不存在的文件 404；吊销后整个链接 404；乱写的 token 404', async () => {
    const env = makeEnv();
    const a = donor(36);
    const gone = donor(37);
    await put(env, a, apkg());
    await put(env, gone, apkg());
    await withKey(env, 'DELETE', gone);
    const f = await feed(env);
    const other = await feed(env, 'other');
    expect((await call(env, 'GET', pathOf(`${f.url}${gone.id}.apkg`), { now: NOW + 1 })).status).toBe(404);
    expect((await call(env, 'GET', pathOf(`${f.url}${donor(99).id}.apkg`), { now: NOW + 1 })).status).toBe(404);
    expect((await call(env, 'GET', pathOf(`${f.url}nope.txt`), { now: NOW + 1 })).status).toBe(404);

    const r = await call(env, 'DELETE', `/v1/admin/srs-donations/feeds/${f.id}`, { headers: basic, now: NOW + 2 });
    expect(r.data).toEqual({ id: f.id, revokedAt: NOW + 2 });
    expect((await call(env, 'DELETE', `/v1/admin/srs-donations/feeds/${f.id}`, { headers: basic, now: NOW + 3 })).data)
      .toEqual({ id: f.id, revokedAt: NOW + 2 });
    expect((await call(env, 'DELETE', '/v1/admin/srs-donations/feeds/999', { headers: basic, now: NOW })).status).toBe(404);
    expect((await call(env, 'GET', pathOf(f.url), { now: NOW + 3 })).status).toBe(404);
    expect((await call(env, 'GET', pathOf(`${f.url}${a.id}.apkg`), { now: NOW + 3 })).status).toBe(404);
    // 吊销一个不影响另一个；而且长期有效（一年后照样能用）。
    expect((await call(env, 'GET', pathOf(other.url), { now: NOW + 365 * DAY })).status).toBe(200);

    expect((await call(env, 'GET', `/d/srs-donations/${'0'.repeat(64)}/`, { now: NOW })).status).toBe(404);
    expect((await call(env, 'GET', '/d/srs-donations/nope/', { now: NOW })).status).toBe(404);
  });

  it('统计接口', async () => {
    const env = makeEnv();
    await put(env, donor(40), apkg(40), { reviews: '1000', cards: '10' });
    await put(env, donor(41), apkg(60), { reviews: '3000', cards: '20' });
    await withKey(env, 'DELETE', donor(41));
    const f = await feed(env);
    await call(env, 'DELETE', `/v1/admin/srs-donations/feeds/${f.id}`, { headers: basic, now: NOW + 1 });
    const r = await call(env, 'GET', '/v1/admin/srs-donations', { headers: basic, now: NOW + 2 });
    expect(r.status).toBe(200);
    expect(r.data).toMatchObject({ donors: 1, reviews: 1000, cards: 10, bytes: 40, withdrawals: 1, formats: { apkg: 1, revlog: 0 } });
    expect(r.data.pool).toEqual({ usedBytes: 40, quotaBytes: poolQuota(env, 'donation') });
    expect(r.data.feeds).toEqual([{ id: f.id, label: 'anki-rwkv', createdAt: NOW, revokedAt: NOW + 1 }]);
  });
});

describe('scripts/srs_donation_feed.mjs', () => {
  it('parseArgs / requestOf', () => {
    expect(parseArgs([])).toMatchObject({ cmd: 'stats', arg: null });
    expect(parseArgs(['create', 'anki-rwkv', '--base', 'https://x.test/'])).toEqual({
      cmd: 'create', arg: 'anki-rwkv', base: 'https://x.test',
    });
    expect(() => parseArgs(['revoke', 'abc'])).toThrow(/usage/);
    expect(() => parseArgs(['create'])).toThrow(/usage/);
    expect(() => parseArgs(['--nope'])).toThrow(/unknown/);
    expect(requestOf({ cmd: 'revoke', arg: '3', base: 'https://x.test' })).toEqual({
      url: 'https://x.test/v1/admin/srs-donations/feeds/3', init: { method: 'DELETE' },
    });
    expect(requestOf({ cmd: 'create', arg: 'a', base: 'https://x.test' }).init).toMatchObject({
      method: 'POST', body: '{"label":"a"}',
    });
  });
});

describe('公开统计 GET /v1/srs-donations/stats', () => {
  const stats = (env, opts = {}) => call(env, 'GET', '/v1/srs-donations/stats', { now: NOW, ...opts });

  it('无记录：{donors:0, reviews:0}，无需 Authorization，no-store', async () => {
    const env = makeEnv();
    const r = await stats(env);
    expect(r.status).toBe(200);
    expect(r.data).toEqual({ donors: 0, reviews: 0 });
    expect(r.res.headers.get('Cache-Control')).toBe('no-store');
  });

  it('两次上传后合计；撤回后减少', async () => {
    const env = makeEnv();
    await put(env, donor(500), apkg(), { reviews: '1000', cards: '10' });
    await put(env, donor(501), apkg(), { reviews: '3000', cards: '20' });
    expect((await stats(env)).data).toEqual({ donors: 2, reviews: 4000 });
    await withKey(env, 'DELETE', donor(501));
    expect((await stats(env)).data).toEqual({ donors: 1, reviews: 1000 });
  });

  it('非 GET → 405', async () => {
    const env = makeEnv();
    for (const m of ['POST', 'PUT', 'DELETE']) {
      expect((await call(env, m, '/v1/srs-donations/stats', { now: NOW })).status).toBe(405);
    }
  });
});
