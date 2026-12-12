// SRS 复习历史捐赠（src/srs_donations.js，迁移 0027）：上传 / 覆盖 / 查询 / 撤回、限流与配额、长期 feed 下载（迁移 0029）、公开统计。
import { describe, expect, it } from 'vitest';
import { call, makeEnv, nextIp } from './harness.js';
import { SRS_DONATION_LIMITS, donationKey, donorKeyHash, extrasKey } from '../src/srs_donations.js';
import { poolQuota } from '../src/budget.js';
import { parseArgs, requestOf } from '../scripts/srs_donation_feed.mjs';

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
    expect(r.data).toEqual({ donated: true, reviews: 1234, cards: 200, updatedAt: NOW, format: 'apkg' });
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
    expect(r.data).toEqual({ donated: true, reviews: 2000, cards: 300, updatedAt: NOW + 10, format: 'apkg' });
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
    expect(r.data).toEqual({ donated: true, reviews: 1234, cards: 200, updatedAt: NOW, format: 'revlog' });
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
      donated: true, reviews: 1234, cards: 200, updatedAt: NOW, format: 'revlog', extrasBytes: 40, extrasUpdatedAt: NOW + 5,
    });
    expect(env.MEDIA.store.get(extrasKey(d.id)).bytes).toEqual(body);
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
    expect(env.MEDIA.store.has(extrasKey(d.id))).toBe(false);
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
    expect(env.MEDIA.store.has(extrasKey(d.id))).toBe(false);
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
    expect(env.MEDIA.store.has(extrasKey(d.id))).toBe(false);
    expect(env.MEDIA.store.has(donationKey(d.id, 'revlog'))).toBe(false);
    expect(donationBytes(env)).toBe(0);
    expect(otherPools(env)).toEqual({ bytes: 0, video_bytes: 0 });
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
    expect(r.data).toEqual({ donated: true, reviews: 5000, cards: 700, updatedAt: NOW, format: 'apkg' });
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
