// 测试装置：真 SQLite（node:sqlite）上的 D1 适配层 + 内存 R2 + 签名请求构造器。
// 用真 SQLite 跑真迁移，是因为本服务的正确性几乎全在 SQL（json_each 集合写入、
// 窗口函数排名、upsert 合并）——正则假 D1 验证不了这些。

import { createRequire } from 'node:module';
import { readFileSync, readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import worker from '../src/worker.js';
import { signingString } from '../src/auth.js';
import { b64urlEncode } from '../src/util.js';
import { clearSnapshotMemo, refreshSnapshots } from '../src/snapshots.js';

// vite 会剥掉 'node:' 前缀，而 sqlite 只能以 'node:sqlite' 加载 → 走 require 绕开 vite 解析。
const { DatabaseSync } = createRequire(import.meta.url)('node:sqlite');

const MIGRATIONS_DIR = fileURLToPath(new URL('../migrations/', import.meta.url));
// 与 `wrangler d1 migrations apply` 同序：按文件名升序逐个应用全部迁移。
const MIGRATIONS = readdirSync(MIGRATIONS_DIR).filter((f) => f.endsWith('.sql')).sort();

function checkBind(v) {
  // 与 D1 一致：不接受 undefined / boolean。
  if (v === undefined) throw new Error('D1_TYPE_ERROR: undefined bind');
  if (typeof v === 'boolean') throw new Error('D1_TYPE_ERROR: boolean bind');
  return v;
}

/**
 * D1 的 compound SELECT 上限（SQLITE_LIMIT_COMPOUND_SELECT）只有 5 段，本地 SQLite 默认 500：
 * 线上实测第 6 段即报错。node:sqlite 调不了这个上限，这里按同一口径拒绝，免得拼 UNION 的
 * 查询在测试里全绿、上线就 500。子查询里的 UNION 也一并计入（比 SQLite 严，不会放过真错误）。
 */
export const D1_MAX_COMPOUND_TERMS = 5;

function checkCompound(sql) {
  const ops = sql.match(/\b(UNION|INTERSECT|EXCEPT)\b/gi);
  if (ops && ops.length + 1 > D1_MAX_COMPOUND_TERMS) {
    throw new Error('D1_ERROR: too many terms in compound SELECT: SQLITE_ERROR');
  }
}

/**
 * delayMs > 0：每次 D1 往返前真实等待（setTimeout），模拟线上网络往返——同步的 node:sqlite
 * 否则复现不出「两个并发请求都在对方提交前读到旧状态」的竞争窗口。
 */
export function makeD1({ delayMs = 0 } = {}) {
  const pause = () => (delayMs > 0 ? new Promise((r) => setTimeout(r, delayMs)) : null);
  const db = new DatabaseSync(':memory:');
  for (const f of MIGRATIONS) db.exec(readFileSync(MIGRATIONS_DIR + f, 'utf8'));
  const plain = (r) => (r ? { ...r } : null);
  function stmt(sql, args) {
    checkCompound(sql);
    return {
      sql,
      args,
      bind: (...a) => stmt(sql, a.map(checkBind)),
      async first(col) {
        await pause();
        const r = plain(db.prepare(sql).get(...args));
        return r && col ? r[col] : r;
      },
      async all() {
        await pause();
        return { results: db.prepare(sql).all(...args).map(plain) };
      },
      async run() {
        await pause();
        const r = db.prepare(sql).run(...args);
        return { success: true, meta: { changes: Number(r.changes) } };
      },
    };
  }
  return {
    raw: db,
    prepare: (sql) => stmt(sql, []),
    async batch(stmts) {
      await pause();
      db.exec('BEGIN');
      try {
        const out = [];
        // 与 D1 一致：batch 的每条结果都带 results（RETURNING 行）与 meta.changes。
        for (const s of stmts) {
          // 读语句（SELECT / RETURNING）与 D1 一样带回结果行。
          if (db.prepare(s.sql).columns().length > 0) {
            const rows = db.prepare(s.sql).all(...s.args).map(plain);
            out.push({ success: true, results: rows, meta: { changes: rows.length } });
          } else {
            const r = db.prepare(s.sql).run(...s.args);
            out.push({ success: true, meta: { changes: Number(r.changes) }, results: [] });
          }
        }
        db.exec('COMMIT');
        return out;
      } catch (e) {
        db.exec('ROLLBACK');
        throw e;
      }
    },
  };
}

/**
 * 模拟 Workers 运行时全局 FixedLengthStream（Node 没有）：按声明长度封口的 TransformStream，
 * 实际字节超出或结束时不等于声明长度都让流出错——与 Workers 一样，R2 put 随之失败。
 */
if (typeof globalThis.FixedLengthStream === 'undefined') {
  globalThis.FixedLengthStream = class FixedLengthStream extends TransformStream {
    constructor(expected) {
      const want = Number(expected);
      let seen = 0;
      super({
        transform(chunk, controller) {
          seen += chunk.byteLength;
          if (seen > want) throw new TypeError(`FixedLengthStream: ${seen} > ${want}`);
          controller.enqueue(chunk);
        },
        flush() {
          if (seen !== want) throw new TypeError(`FixedLengthStream: ${seen} != ${want}`);
        },
      });
    }
  };
}

/**
 * 内存 R2。put 吃字节或 ReadableStream（流就读完再存，流出错照抛）；lastPutWasStream 记最近一次 put
 * 收到的是不是流（断言「视频是流式写入、没在 Worker 里整读」）。get 支持 {range: {offset, length}}。
 */
export function makeR2() {
  const store = new Map();
  const r2 = {
    store,
    lastPutWasStream: false,
    async put(key, bytes, opts = {}) {
      r2.lastPutWasStream = bytes instanceof ReadableStream;
      const data = r2.lastPutWasStream ? new Uint8Array(await new Response(bytes).arrayBuffer()) : new Uint8Array(bytes);
      store.set(key, { bytes: data, httpMetadata: opts.httpMetadata || {} });
    },
    async get(key, opts = {}) {
      const o = store.get(key);
      if (!o) return null;
      const r = opts && opts.range;
      const body = r ? o.bytes.subarray(r.offset, r.offset + (r.length ?? o.bytes.length)) : o.bytes;
      return { body, size: o.bytes.length, httpMetadata: o.httpMetadata };
    },
    async head(key) {
      const o = store.get(key);
      return o ? { size: o.bytes.length } : null;
    },
    async delete(keys) {
      for (const k of Array.isArray(keys) ? keys : [keys]) store.delete(k);
    },
  };
  return r2;
}

/**
 * 测试 env。sent = 假发信器收到的邮件；autoSnapshot = 每个成功的写请求后立刻刷新榜单快照
 * （生产由定时任务每 30 分钟刷新；测快照滞后语义的用例把它关掉）。
 */
export function makeEnv(over = {}) {
  clearSnapshotMemo();
  const sent = [];
  return {
    DB: makeD1({ delayMs: over.d1DelayMs ?? 0 }),
    MEDIA: makeR2(),
    ADMIN_USER: 'admin',
    ADMIN_PASS: 'pw',
    EMAIL_PEPPER: 'test-pepper',
    EMAIL_SENDER: async (to, subject, text) => {
      sent.push({ to, subject, text });
    },
    sent,
    autoSnapshot: true,
    // 项目数据（project_stats.js）的外部请求：测试里一律离线，要数据的用例自己换成假上游。
    PROJECT_FETCH: async () => new Response('offline', { status: 503 }),
    ...over,
  };
}

/** 最近一封发给 email 的验证码。 */
export function lastCode(env, email) {
  const mail = [...env.sent].reverse().find((m) => m.to === email.trim().toLowerCase());
  if (!mail) return null;
  return /\b(\d{6})\b/.exec(mail.text)[1];
}

export async function newKey() {
  const pair = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']);
  const spki = new Uint8Array(await crypto.subtle.exportKey('spki', pair.publicKey));
  return { ...pair, spki, pubkey: b64urlEncode(spki) };
}

export const BASE = 'https://rank.example.com';

/**
 * 发一个请求到 Worker。opts：
 *   key        签名钥匙（省略 = 匿名）
 *   account    X-Fushi-Account（注册时省略）
 *   time       签名时刻（默认 now）
 *   now        服务器时刻（默认 Date.now()）
 *   body       对象（JSON）或 Uint8Array
 *   headers    额外头
 *   ctx        Workers 的 ExecutionContext（省略 = 没有 waitUntil，后台任务在响应前做完）
 */
let lastTime = 0;
export async function call(env, method, path, opts = {}) {
  const now = opts.now ?? Date.now();
  // 真客户端的签名时刻单调递增（写请求防重放要求）；测试同一 now 下连发也照此。
  // 只在离 now 一分钟内递增——否则把「服务器时刻推到未来」的用例后面的调用全部拖成 stale_time。
  const time = opts.time ?? (lastTime = lastTime >= now && lastTime - now < 60000 ? lastTime + 1 : now);
  let bytes = new Uint8Array();
  const headers = { ...(opts.headers || {}) };
  if (opts.body instanceof Uint8Array) {
    bytes = opts.body;
  } else if (opts.body !== undefined) {
    bytes = new TextEncoder().encode(JSON.stringify(opts.body));
    headers['Content-Type'] = 'application/json';
  }
  if (opts.key) {
    const u = new URL(BASE + path);
    const msg = await signingString(method, u.pathname + u.search, time, bytes);
    const sig = new Uint8Array(
      await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, opts.key.privateKey, new TextEncoder().encode(msg)),
    );
    headers['X-Fushi-Time'] = String(time);
    headers['X-Fushi-Sig'] = opts.badSig ? b64urlEncode(new Uint8Array(64)) : b64urlEncode(sig);
    if (opts.account) headers['X-Fushi-Account'] = opts.account;
  }
  const req = new Request(BASE + path, {
    method,
    headers,
    body: method === 'GET' || method === 'HEAD' ? undefined : bytes,
  });
  // Workers 运行时在 request.cf 上给出边缘判出的地区等元数据；Node 的 Request 没有，按需补上。
  if (opts.cf) Object.defineProperty(req, 'cf', { value: opts.cf });
  const realNow = Date.now;
  Date.now = () => now;
  try {
    const res = await worker.fetch(req, env, opts.ctx);
    if (env.autoSnapshot && method !== 'GET' && res.status < 300) await refreshSnapshots(env, now);
    const text = res.status === 204 ? '' : await res.text();
    let data = null;
    try {
      data = text ? JSON.parse(text) : null;
    } catch {
      data = text;
    }
    return { status: res.status, data, res };
  } finally {
    Date.now = realNow;
  }
}

/**
 * 走完整的邮箱验证码流程注册一个用户，返回 {key, email, id, ...account}。
 * 每次用不同的 CF-Connecting-IP 与邮箱，绕开按 IP / 邮箱的限流。
 */
let ipSeq = 0;
let mailSeq = 0;
export function nextIp() {
  ipSeq += 1;
  return `10.${(ipSeq >> 16) & 255}.${(ipSeq >> 8) & 255}.${ipSeq & 255}`;
}
export async function registerUser(env, nickname, opts = {}) {
  const key = opts.key ?? (await newKey());
  const email = opts.email ?? `user${++mailSeq}@example.com`;
  const ip = nextIp();
  const sent = await call(env, 'POST', '/v1/email/code', {
    body: { email, purpose: 'register' },
    headers: { 'CF-Connecting-IP': ip },
    now: opts.now,
  });
  if (sent.status !== 202) throw new Error(`email code failed ${sent.status} ${JSON.stringify(sent.data)}`);
  const r = await call(env, 'POST', '/v1/register', {
    key,
    body: { pubkey: key.pubkey, nickname, email, code: lastCode(env, email) },
    headers: { 'CF-Connecting-IP': ip },
    now: opts.now,
  });
  if (r.status !== 201) throw new Error(`register failed ${r.status} ${JSON.stringify(r.data)}`);
  return { key, email, ...r.data };
}

export function entry(kind, refs, title, extra = {}) {
  return { kind, refs, title, author: '', chars: 0, ms: 0, ...extra };
}

export const JPEG = jpegHeader(384, 384);

/** 只有文件头的 JPEG：SOI + APP0 + 声明了宽高的 SOF0（没有像素数据，解不开）。 */
export function jpegHeader(width, height) {
  return new Uint8Array([
    0xff, 0xd8, 0xff, 0xe0, 0, 16, 0x4a, 0x46, 0x49, 0x46, 0, 1, 1, 0, 0, 1, 0, 1, 0, 0,
    0xff, 0xc0, 0, 17, 8, height >> 8, height & 0xff, width >> 8, width & 0xff, 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1,
  ]);
}

/**
 * 解析歧义 JPEG：SOI 后是 `FF 00`，照长度跳会越过真 SOF（real×real）落到 COM 段里假的 64x64 SOF；libjpeg 把
 * `FF 00` 当垃圾续扫，用的是真 SOF（BUG-6459）。
 */
export function ambiguousJpeg(real) {
  const sof = (side) => [
    0xff, 0xc0, 0, 17, 8, side >> 8, side & 0xff, side >> 8, side & 0xff, 3, 1, 0x22, 0, 2, 0x11, 1, 3, 0x11, 1,
  ];
  const fake = sof(64);
  const skipped = [...sof(real), 0xff, 0xfe, 0, fake.length + 2];
  return new Uint8Array([0xff, 0xd8, 0xff, 0, 0, skipped.length + 2, ...skipped, ...fake]);
}

// 真 JPEG 构造器（封面哈希测试用）：独立模块，免得 node 直接跑的生成脚本把 worker.js 一起拉进来。
export { coverJpeg, withExifOrientation } from './jpeg.js';

/** PNG 头 + IHDR（宽高 w×h；服务端只读文件头，不解码像素）。 */
export function pngHeader(w = 1, h = 1) {
  const b = new Uint8Array(33);
  b.set([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]);
  new DataView(b.buffer).setUint32(16, w);
  new DataView(b.buffer).setUint32(20, h);
  b.set([8, 2, 0, 0, 0], 24);
  return b;
}
