// 反馈样本文件附件（槽位 f0..f2，拍板台 PLFh2VXDcN / ZbLcRNOvKU）：扩展名白名单 + 魔数、
// 原文件名清洗、流式写大附件池、开发者只能作附件下载（文本类可纯文本查看）、反馈人取不回、到期清理。
import { readFileSync } from 'node:fs';
import { describe, expect, it } from 'vitest';
import { BASE, call, makeEnv, nextIp, registerUser } from './harness.js';
import worker from '../src/worker.js';
import { FEEDBACK_LIMITS, purgeFeedbackVideos } from '../src/feedback.js';
import { FILE_HEAD_BYTES, FILE_NAME_MAX, fileDisposition, headMatches, parseFileName } from '../src/feedback_files.js';

const NOW = Date.UTC(2026, 10, 16, 12);
const DAY = 24 * 3600 * 1000;
const basic = { Authorization: `Basic ${btoa('admin:pw')}` };
const enc = (s) => new TextEncoder().encode(s);
const KINDLE_FIXTURES_DIR = new URL('../../../native/fushi_compute/testdata/kindle/', import.meta.url);
const ARCHIVE_FIXTURES_DIR = new URL('../../../packages/fushi_compute/test/fixtures/archive/', import.meta.url);
const AUDIO_FIXTURES_DIR = new URL('../../../native/fushi_music/tests/fixtures/library/Formats/', import.meta.url);
/** 仓库里的真实样本：[目录, 文件, 上传时叫什么]。 */
const REAL_SAMPLES = [
  [ARCHIVE_FIXTURES_DIR, 'plain.7z', 'dict.7z'],
  [ARCHIVE_FIXTURES_DIR, 'plain.7z', 'comic.cb7'],
  [ARCHIVE_FIXTURES_DIR, 'rar/m3_default.rar', 'comic.cbr'],
  [ARCHIVE_FIXTURES_DIR, 'rar/compressed_text_rar300.rar', 'dict.rar'],
  [AUDIO_FIXTURES_DIR, 'dsd.dsf', 'a.dsf'],
  [AUDIO_FIXTURES_DIR, 'layer2.mp2', 'a.mp2'],
  [AUDIO_FIXTURES_DIR, 'sample.ac3', 'a.ac3'],
  [AUDIO_FIXTURES_DIR, 'sample.eac3', 'a.eac3'],
  [AUDIO_FIXTURES_DIR, 'tta.tta', 'a.tta'],
  [AUDIO_FIXTURES_DIR, 'wavpack.wv', 'a.wv'],
];
const KINDLE_FIXTURES = [
  'novel_kf7.mobi',
  'novel_joint.mobi',
  'novel_kf8.azw3',
  'comic_kf7.mobi',
  'comic_joint.mobi',
  'comic_kf8.azw3',
];

const MD = enc('# 复现步骤\n\n1. 导入这本书\n2. 翻到第三章\n');
function zipHead(n = 64) {
  const b = new Uint8Array(n);
  b.set([0x50, 0x4b, 0x03, 0x04], 0);
  return b;
}
function mdictHead() {
  const b = new Uint8Array(64);
  b.set([0, 0, 0x10, 0x00], 0);
  b.set(new Uint8Array([...'<Dictionary'].flatMap((c) => [c.charCodeAt(0), 0])), 4);
  return b;
}
function mobiHead(tag = 'BOOKMOBI', { length = 78, prefix = null } = {}) {
  const b = new Uint8Array(length);
  if (prefix) b.set(prefix, 0);
  const tagBytes = enc(tag);
  b.set(tagBytes.subarray(0, Math.max(0, length - 60)), 60);
  return b;
}

function submit(env, opts = {}) {
  return call(env, 'POST', '/v1/feedback', {
    body: { category: 'bug', title: `样本文件 ${Math.random()}`, body: '见附件' },
    headers: { 'CF-Connecting-IP': nextIp() },
    now: opts.now ?? NOW,
  });
}

function putFile(env, f, bytes, { slot = 'f0', name = 'notes.md', length = bytes.length, now = NOW, ip = null } = {}) {
  const headers = { 'X-Fushi-Ticket': f.ticket };
  if (ip !== null) headers['CF-Connecting-IP'] = ip;
  if (name !== null) headers['X-Fushi-File-Name'] = encodeURIComponent(name);
  if (length !== null) headers['Content-Length'] = String(length);
  return call(env, 'PUT', `/v1/feedback/${f.id}/attachments/${slot}`, { body: bytes, headers, now });
}

async function makeDev(env, name = 'dev') {
  const u = await registerUser(env, name, { now: NOW });
  const r = await call(env, 'POST', `/admin/api/accounts/${u.id}/role`, { headers: basic, body: { role: 'dev' }, now: NOW });
  expect(r.status).toBe(200);
  return u;
}

const mediaBytes = (env) => env.DB.raw.prepare('SELECT bytes FROM media_usage').get().bytes;
const videoBytes = (env) => env.DB.raw.prepare('SELECT video_bytes FROM media_usage').get().video_bytes;
const mediaSpent = (env) => env.DB.raw.prepare("SELECT COALESCE(SUM(used), 0) n FROM budgets WHERE kind = 'media'").get().n;
const row = (env, id) => env.DB.raw.prepare('SELECT * FROM feedback WHERE id = ?').get(id);

describe('样本文件上传', () => {
  it('md 文件：流式写 R2、kind=file、存 octet-stream、记原文件名、占大附件池、has_video=1', async () => {
    const env = makeEnv();
    const f = (await submit(env)).data;
    const r = await putFile(env, f, MD, { name: '复现 步骤.md' });
    expect(r.status).toBe(201);
    expect(r.data).toEqual({ slot: 'f0', kind: 'file', bytes: MD.length });
    expect(env.MEDIA.lastPutWasStream).toBe(true);
    const rec = row(env, f.id);
    expect(rec.has_video).toBe(1);
    const [entry] = JSON.parse(rec.attachments);
    expect(entry).toMatchObject({
      slot: 'f0', kind: 'file', bytes: MD.length, type: 'application/octet-stream', name: '复现 步骤.md', ext: 'md',
    });
    expect(entry.key).toMatch(new RegExp(`^f/${f.id}-f0-.+\\.md$`));
    expect(env.MEDIA.store.get(entry.key).httpMetadata.contentType).toBe('application/octet-stream');
    expect(videoBytes(env)).toBe(MD.length);
    expect(mediaBytes(env)).toBe(0);
    expect(mediaSpent(env)).toBe(1);

    // 反馈人详情带上文件名，但取不回文件本身。
    const d = await call(env, 'GET', `/v1/feedback/${f.id}`, { headers: { 'X-Fushi-Ticket': f.ticket }, now: NOW });
    expect(d.data.attachments).toEqual([
      { slot: 'f0', kind: 'file', bytes: MD.length, type: 'application/octet-stream', name: '复现 步骤.md' },
    ]);
    const back = await call(env, 'GET', `/v1/feedback/${f.id}/attachments/f0`, { headers: { 'X-Fushi-Ticket': f.ticket }, now: NOW });
    expect(back.status).toBe(404);
  });

  it('三个槽位各收一次；字幕 / EPUB / MDict / 音视频原件按魔数收下', async () => {
    const env = makeEnv();
    const f = (await submit(env)).data;
    expect((await putFile(env, f, enc('1\n00:00:01,000 --> 00:00:02,000\nこんにちは\n'), { slot: 'f0', name: 'ep01.srt' })).status).toBe(201);
    expect((await putFile(env, f, zipHead(), { slot: 'f1', name: 'book.epub' })).status).toBe(201);
    expect((await putFile(env, f, mdictHead(), { slot: 'f2', name: '大辞林.mdx' })).status).toBe(201);
    const again = await putFile(env, f, MD, { slot: 'f0' });
    expect(again.status).toBe(409);
    expect(again.data.error).toBe('slot_taken');
    expect((await putFile(env, f, MD, { slot: 'f3' })).data.error).toBe('bad_slot');
    expect(JSON.parse(row(env, f.id).attachments).map((a) => a.ext)).toEqual(['srt', 'epub', 'mdx']);
  });

  it('读体之前 / 只读开头就拒：白名单外 415、缺文件名 400、超限 413、魔数不符 415——都不扣预算不占配额', async () => {
    const env = makeEnv();
    const f = (await submit(env)).data;
    for (const name of ['page.html', 'icon.svg', 'setup.exe', 'run.sh', 'noext']) {
      const r = await putFile(env, f, MD, { name });
      expect(r.status).toBe(415);
      expect(r.data.error).toBe('unsupported_file_type');
    }
    const noName = await putFile(env, f, MD, { name: null });
    expect(noName.status).toBe(400);
    expect(noName.data.error).toBe('missing_file_name');
    const big = await putFile(env, f, MD, { length: FEEDBACK_LIMITS.fileMaxBytes + 1 });
    expect(big.status).toBe(413);
    expect((await putFile(env, f, MD, { length: null })).status).toBe(411);
    const fakeEpub = await putFile(env, f, MD, { name: 'book.epub' });
    expect(fakeEpub.status).toBe(415);
    expect(fakeEpub.data.error).toBe('not_a_zip');
    const binaryMd = await putFile(env, f, zipHead(), { name: 'notes.md' });
    expect(binaryMd.status).toBe(415);
    expect(binaryMd.data.error).toBe('not_a_text');
    expect(mediaSpent(env)).toBe(0);
    expect(videoBytes(env)).toBe(0);
    expect(env.MEDIA.store.size).toBe(0);
    expect(row(env, f.id).has_video).toBe(0);
    expect((await putFile(env, f, MD)).status).toBe(201);
  });

  it('Kindle 书（.mobi / .azw / .azw3）：核对 PalmDB 偏移 60..68 魔数，合法放行（含真实 calibre 样本与分块流）、伪造 415 not_a_mobi', async () => {
    const env = makeEnv();
    const dev = await makeDev(env);
    const f = (await submit(env)).data;
    const realAzw3 = readFileSync(new URL('novel_kf8.azw3', KINDLE_FIXTURES_DIR));

    // f0: 合法 .mobi（PalmDOC TEXtREAd）；f1: 合法 .azw（BOOKMOBI）；f2: 真实 calibre .azw3（按 16 字节分块流上传，跨过 64 字节边界读满 68 字节）
    expect((await putFile(env, f, mobiHead('TEXtREAd'), { slot: 'f0', name: 'old.mobi' })).status).toBe(201);
    expect((await putFile(env, f, mobiHead('BOOKMOBI'), { slot: 'f1', name: 'legacy.azw' })).status).toBe(201);
    const chunked = new ReadableStream({
      start(controller) {
        for (let i = 0; i < realAzw3.length; i += 16) {
          controller.enqueue(realAzw3.subarray(i, i + 16));
        }
        controller.close();
      },
    });
    const realNow = Date.now;
    Date.now = () => NOW;
    let streamRes;
    try {
      streamRes = await worker.fetch(new Request(`${BASE}/v1/feedback/${f.id}/attachments/f2`, {
        method: 'PUT',
        duplex: 'half',
        body: chunked,
        headers: {
          'X-Fushi-Ticket': f.ticket,
          'X-Fushi-File-Name': encodeURIComponent('sample.azw3'),
          'Content-Length': String(realAzw3.length),
          'CF-Connecting-IP': nextIp(),
        },
      }), env);
    } finally {
      Date.now = realNow;
    }
    expect(streamRes.status).toBe(201);
    const [a0, a1, a2] = JSON.parse(row(env, f.id).attachments);
    expect([a0.ext, a1.ext, a2.ext]).toEqual(['mobi', 'azw', 'azw3']);
    expect(env.MEDIA.store.get(a2.key).bytes).toEqual(new Uint8Array(realAzw3));

    // 开发者取回一律作附件下载，?view=text 也不渲染。
    const dl = await call(env, 'GET', `/v1/dev/feedback/${f.id}/attachments/f2?view=text`, { key: dev.key, account: dev.id, now: NOW });
    expect(dl.status).toBe(200);
    expect(dl.res.headers.get('Content-Type')).toBe('application/octet-stream');
    expect(dl.res.headers.get('Content-Disposition')).toBe(
      `attachment; filename="fushi-${f.id}-f2.azw3"; filename*=UTF-8''sample.azw3`,
    );

    // 伪造或截断的 .mobi / .azw / .azw3 一律 415 not_a_mobi，不扣预算不占配额。
    const g = (await submit(env)).data;
    const spentBefore = mediaSpent(env);
    const bytesBefore = videoBytes(env);
    const storeBefore = env.MEDIA.store.size;
    for (const [name, body] of [
      ['fake.mobi', enc('<html><body>not a mobi</body></html>'.repeat(3))],
      ['fake.azw', zipHead(80)],
      ['fake.azw3', mobiHead('BOOKMOBI', { length: 64 })],
      ['kfx.azw3', new Uint8Array([...enc('CONT'), ...new Uint8Array(74)])],
    ]) {
      const r = await putFile(env, g, body, { name });
      expect(r.status, name).toBe(415);
      expect(r.data.error, name).toBe('not_a_mobi');
    }
    expect(mediaSpent(env)).toBe(spentBefore);
    expect(videoBytes(env)).toBe(bytesBefore);
    expect(env.MEDIA.store.size).toBe(storeBefore);
    expect(row(env, g.id).has_video).toBe(0);
  });

  it('文本转书纯文本格式（.rst / .org / .log）按纯文本收下，二进制冒充 415 not_a_text', async () => {
    const env = makeEnv();
    const f = (await submit(env)).data;
    expect((await putFile(env, f, enc('Chapter 1\n=========\n\nHello\n'), { slot: 'f0', name: 'book.rst' })).status).toBe(201);
    expect((await putFile(env, f, enc('* Heading\n\nBody\n'), { slot: 'f1', name: 'notes.org' })).status).toBe(201);
    expect((await putFile(env, f, enc('[INFO] started\n'), { slot: 'f2', name: 'trace.log' })).status).toBe(201);
    const g = (await submit(env)).data;
    const bad = await putFile(env, g, zipHead(), { name: 'fake.rst' });
    expect(bad.status).toBe(415);
    expect(bad.data.error).toBe('not_a_text');
  });

  it('每 IP 每天样本文件字节单独一份额度（拍板台 left3660）：超了 429 upload_quota_daily，视频不受影响', async () => {
    const env = makeEnv();
    const f = (await submit(env)).data;
    const ip = '198.51.100.9';
    // 声明满额、实际只发几字节：每次 400 bad_length，但额度按声明长度记上、不退。单个上限（1e8）
    // 不整除日额度（100 MiB），最后一次声明余数把额度恰好占满（count == limit 不拒）。
    const big = FEEDBACK_LIMITS.fileMaxBytes;
    const attempts = Math.floor(FEEDBACK_LIMITS.fileBytesPerIpDay / big);
    const rest = FEEDBACK_LIMITS.fileBytesPerIpDay - attempts * big;
    for (const length of [...Array(attempts).fill(big), ...(rest > 0 ? [rest] : [])]) {
      const filled = await putFile(env, f, MD, { length, ip });
      expect(filled.status).toBe(400);
      expect(filled.data.error).toBe('bad_length');
    }
    const limited = await putFile(env, f, MD, { slot: 'f1', ip });
    expect(limited.status).toBe(429);
    expect(limited.data.error).toBe('upload_quota_daily');
    expect(env.MEDIA.store.size).toBe(0);
    // 视频那份额度没动：同 IP 照传录屏。
    const mp4 = new Uint8Array(32);
    mp4.set([0, 0, 0, 0x18], 0);
    mp4.set(enc('ftypisom'), 4);
    const video = await call(env, 'PUT', `/v1/feedback/${f.id}/attachments/v0`, {
      body: mp4,
      headers: { 'X-Fushi-Ticket': f.ticket, 'Content-Length': String(mp4.length), 'Content-Type': 'video/mp4', 'CF-Connecting-IP': ip },
      now: NOW,
    });
    expect(video.status).toBe(201);
    // 别的 IP、次日窗口照传。
    expect((await putFile(env, f, MD, { slot: 'f1', ip: '198.51.100.10' })).status).toBe(201);
    const g = (await submit(env, { now: NOW + DAY })).data;
    expect((await putFile(env, g, MD, { ip, now: NOW + DAY })).status).toBe(201);
  });

  it('上限取值（与客户端同值由 contract/feedback_wire.js 保证，见 wire_contract.test.js）', () => {
    expect(FEEDBACK_LIMITS.fileMaxBytes).toBe(100 * 1000 * 1000);
    expect(FEEDBACK_LIMITS.files).toBe(3);
    expect(FEEDBACK_LIMITS.fileBytesPerIpDay).toBe(100 * 1024 * 1024);
    expect(FEEDBACK_LIMITS.videoBytesPerIpDay).toBe(200 * 1024 * 1024);
  });
});

describe('开发者取样本文件', () => {
  it('一律作附件下载：octet-stream + attachment + nosniff + sandbox CSP；ASCII 回退名不含用户字符', async () => {
    const env = makeEnv();
    const dev = await makeDev(env);
    const f = (await submit(env)).data;
    await putFile(env, f, zipHead(), { name: '"evil"\r\n<x>.epub' });
    const r = await call(env, 'GET', `/v1/dev/feedback/${f.id}/attachments/f0`, { key: dev.key, account: dev.id, now: NOW });
    expect(r.status).toBe(200);
    expect(r.res.headers.get('Content-Type')).toBe('application/octet-stream');
    expect(r.res.headers.get('X-Content-Type-Options')).toBe('nosniff');
    expect(r.res.headers.get('Content-Security-Policy')).toBe("default-src 'none'; sandbox");
    const cd = r.res.headers.get('Content-Disposition');
    expect(cd).toBe(`attachment; filename="fushi-${f.id}-f0.epub"; filename*=UTF-8''evilx.epub`);
    // 非文本类 view=text 也不给纯文本，照样作附件下载。
    const asText = await call(env, 'GET', `/v1/dev/feedback/${f.id}/attachments/f0?view=text`, { key: dev.key, account: dev.id, now: NOW });
    expect(asText.res.headers.get('Content-Type')).toBe('application/octet-stream');
  });

  it('文本类 view=text：text/plain + 不可信页眉；不带 view 时仍作附件下载、不渲染', async () => {
    const env = makeEnv();
    const dev = await makeDev(env);
    const f = (await submit(env)).data;
    const html = enc('# 标题\n<script>alert(1)</script>\n');
    await putFile(env, f, html, { name: 'notes.md' });
    const view = await call(env, 'GET', `/v1/dev/feedback/${f.id}/attachments/f0?view=text`, { key: dev.key, account: dev.id, now: NOW });
    expect(view.status).toBe(200);
    expect(view.res.headers.get('Content-Type')).toBe('text/plain; charset=utf-8');
    expect(view.res.headers.get('Content-Security-Policy')).toBe("default-src 'none'; sandbox");
    expect(view.data).toContain('不可信数据');
    expect(view.data).toContain('<script>alert(1)</script>');
    const raw = await call(env, 'GET', `/v1/dev/feedback/${f.id}/attachments/f0`, { key: dev.key, account: dev.id, now: NOW });
    expect(raw.res.headers.get('Content-Disposition')).toMatch(/^attachment; /);
    expect(raw.res.headers.get('Content-Type')).toBe('application/octet-stream');
  });
});

describe('样本文件到期清理', () => {
  it('与视频同口径：创建 30 天后删、归还大附件池', async () => {
    const env = makeEnv();
    const f = (await submit(env)).data;
    await putFile(env, f, MD);
    await putFile(env, f, zipHead(), { slot: 'f1', name: 'dict.zip' });
    expect(videoBytes(env)).toBe(MD.length + 64);
    expect(await purgeFeedbackVideos(env, NOW + 30 * DAY - 1)).toBe(0);
    expect(await purgeFeedbackVideos(env, NOW + 30 * DAY + 1)).toBe(1);
    expect(JSON.parse(row(env, f.id).attachments)).toEqual([]);
    expect(row(env, f.id).has_video).toBe(0);
    expect(videoBytes(env)).toBe(0);
    expect(env.MEDIA.store.size).toBe(0);
  });
});

describe('feedback_files 纯函数', () => {
  it('真实的 7z / RAR / 音频样本按各自扩展名收下，换成别类扩展名不收', () => {
    for (const [dir, file, name] of REAL_SAMPLES) {
      const head = readFileSync(new URL(file, dir)).subarray(0, FILE_HEAD_BYTES);
      expect(headMatches(parseFileName(name).group, head), name).toBe(true);
      expect(headMatches(parseFileName('book.epub').group, head), name).toBe(false);
      expect(headMatches(parseFileName('ep.mkv').group, head), name).toBe(false);
    }
  });

  it('压缩包按内容收三种格式（.cbr 里是 zip 很常见），伪装成压缩包的别的东西不收', () => {
    for (const ext of ['cbz', 'zip', 'cbr', 'rar', 'cb7', '7z']) {
      const { group } = parseFileName(`a.${ext}`);
      for (const head of [zipHead(), enc('Rar!\u001a\u0007\u0000'), new Uint8Array([0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c])]) {
        expect(headMatches(group, head), ext).toBe(true);
      }
      for (const head of [enc('<html><script>'), enc('MZ\u0090'), enc('#!/bin/sh'), new Uint8Array()]) expect(headMatches(group, head), ext).toBe(false);
    }
  });

  it('其余音视频容器的文件头', () => {
    const bytes = (text) => Uint8Array.from(text, (c) => c.charCodeAt(0));
    const asf = '\x30\x26\xb2\x75\x8e\x66\xcf\x11';
    const heads = {
      w64: 'riff\x2e\x91\xcf\x11', aiff: 'FORM\0\0\0\0AIFF', aifc: 'FORM\0\0\0\0AIFC', ape: 'MAC ', tak: 'tBaK', mpc: 'MPCK', dff: 'FRM8',
      caf: 'caff', wma: asf, wmv: asf, flv: 'FLV\x01', mpg: '\0\0\x01\xb3', vob: '\0\0\x01\xba', rmvb: '.RMF',
      ts: '\x47\x40\0\x10', m2ts: '\0\0\0\0\x47\x40', ogv: 'OggS', oga: 'OggS', mka: '\x1a\x45\xdf\xa3',
    };
    for (const [ext, head] of Object.entries(heads)) {
      const { group } = parseFileName(`a.${ext}`);
      expect(headMatches(group, bytes(head)), ext).toBe(true);
      expect(headMatches(group, enc('<html><script>alert(1)</script>')), ext).toBe(false);
      expect(headMatches(group, enc('MZ\u0090\0\u0003\0')), ext).toBe(false);
    }
  });

  it('headMatches 各分组', () => {
    expect(headMatches('text', enc('hello'))).toBe(true);
    expect(headMatches('text', new Uint8Array([0x68, 0, 0x69]))).toBe(false);
    expect(headMatches('text', new Uint8Array([0xff, 0xfe, 0x68, 0]))).toBe(true);
    expect(headMatches('text', new Uint8Array())).toBe(false);
    expect(headMatches('zip', zipHead())).toBe(true);
    expect(headMatches('pdf', enc('%PDF-1.7'))).toBe(true);
    expect(headMatches('mdict', mdictHead())).toBe(true);
    expect(headMatches('mp3', enc('ID3\u0004'))).toBe(true);
    expect(headMatches('mp3', new Uint8Array([0xff, 0xfb, 0x90]))).toBe(true);
    expect(headMatches('aac', new Uint8Array([0xff, 0xf1, 0x50]))).toBe(true);
    expect(headMatches('flac', enc('fLaC'))).toBe(true);
    expect(headMatches('ogg', enc('OggS'))).toBe(true);
    expect(headMatches('wav', enc('RIFF\0\0\0\0WAVE'))).toBe(true);
    expect(headMatches('avi', enc('RIFF\0\0\0\0AVI '))).toBe(true);
    expect(headMatches('wav', enc('RIFF\0\0\0\0AVI '))).toBe(false);
    expect(headMatches('bmff', enc('\0\0\0\u0018ftypM4A '))).toBe(true);
    expect(headMatches('ebml', new Uint8Array([0x1a, 0x45, 0xdf, 0xa3]))).toBe(true);
    expect(headMatches('mobi', mobiHead('BOOKMOBI'))).toBe(true);
    expect(headMatches('mobi', mobiHead('bookmobi'))).toBe(true);
    expect(headMatches('mobi', mobiHead('TEXtREAd'))).toBe(true);
    expect(headMatches('mobi', mobiHead('BOOKMOBI', { length: 68 }))).toBe(true);
    // 书名（offset 0..32）恰巧以 PK 或 <!DOCTYPE 开头仍是合法 PalmDB。
    expect(headMatches('mobi', mobiHead('BOOKMOBI', { prefix: new Uint8Array([0x50, 0x4b, 0x03, 0x04]) }))).toBe(true);
    expect(headMatches('mobi', mobiHead('BOOKMOBI', { prefix: enc('<!DOCTYPE html>') }))).toBe(true);
    for (const fixture of KINDLE_FIXTURES) {
      const head = readFileSync(new URL(fixture, KINDLE_FIXTURES_DIR)).subarray(0, FILE_HEAD_BYTES);
      expect(headMatches('mobi', head), fixture).toBe(true);
    }
    expect(headMatches('mobi', mobiHead('BOOKMOBI', { length: 64 }))).toBe(false);
    expect(headMatches('mobi', new Uint8Array(78))).toBe(false);
    expect(headMatches('mobi', mobiHead('textread'))).toBe(false);
    expect(headMatches('mobi', zipHead(80))).toBe(false);
    expect(headMatches('mobi', enc('%PDF-1.7'.padEnd(80, ' ')))).toBe(false);
    expect(headMatches('mobi', new Uint8Array([0xea, ...enc('DRMION'), 0xee, ...new Uint8Array(70)]))).toBe(false);
    expect(headMatches('mobi', new Uint8Array([...enc('TPZ0'), ...new Uint8Array(74)]))).toBe(false);
    expect(headMatches('mobi', new Uint8Array([...enc('CONT'), ...new Uint8Array(74)]))).toBe(false);
    expect(headMatches('nope', enc('x'))).toBe(false);
  });

  it('parseFileName：只留最后一段、去危险字符、扩展名小写判白名单、超长截主名保扩展名', () => {
    expect(parseFileName(encodeURIComponent('C:\\Users\\me\\..\\a<b>.SRT'))).toEqual({ name: 'ab.SRT', ext: 'srt', group: 'text' });
    expect(parseFileName(encodeURIComponent('../../.hidden.md')).name).toBe('hidden.md');
    const long = parseFileName(encodeURIComponent(`${'あ'.repeat(300)}.epub`));
    expect([...long.name].length).toBe(FILE_NAME_MAX);
    expect(long.name.endsWith('.epub')).toBe(true);
    expect(() => parseFileName('%E0%A4%A')).toThrow();
    expect(() => parseFileName(encodeURIComponent('x.html'))).toThrow();
    expect(() => parseFileName('')).toThrow();
  });

  it('fileDisposition：RFC 5987 编码原名，回退名只用 id / 槽位 / 白名单扩展名', () => {
    expect(fileDisposition('abcdefgh', { slot: 'f1', ext: 'md', name: "it's (1).md" }))
      .toBe("attachment; filename=\"fushi-abcdefgh-f1.md\"; filename*=UTF-8''it%27s%20%281%29.md");
    expect(fileDisposition('abcdefgh', { slot: 'f1', ext: '../x' })).toBe('attachment; filename="fushi-abcdefgh-f1.bin"');
  });
});
