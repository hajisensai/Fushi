// 拍板台 / leaderboard 脚本代理支持（Issue #6338）：
// 在设了 HTTPS_PROXY / HTTP_PROXY / ALL_PROXY（及小写变体）的环境里，默认 node 执行自动走代理；
// 未设代理或命中 NO_PROXY 时直连不变；并守卫 services/leaderboard/scripts/*.mjs 不再出现裸 fetch。
import crypto from 'node:crypto';
import { execFile } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import http from 'node:http';
import https from 'node:https';
import net from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { pickBackend } from '../scripts/decisions.mjs';
import {
  createProxyFetch, enableEnvProxy, envFetch, pickProxyForUrl, resolveProxyConfig, shouldBypassProxy,
  supportsNativeHttpForwardProxy, wranglerProxyEnv,
} from '../scripts/env_proxy.mjs';
import { throughApi } from '../scripts/sched_health.mjs';
import { pullContent } from '../scripts/srs_content_pull.mjs';
import { validateWranglerArgs, wrangler } from '../scripts/wrangler.mjs';

const execFileAsync = promisify(execFile);
const SCRIPTS_DIR = fileURLToPath(new URL('../scripts', import.meta.url));
const DECISIONS_SCRIPT = join(SCRIPTS_DIR, 'decisions.mjs');
const FEED_SCRIPT = join(SCRIPTS_DIR, 'srs_donation_feed.mjs');
const PLACEHOLDER_TOKEN = `fdk_${'p'.repeat(43)}`;
const REAL_TOKEN = `fdk_${'r'.repeat(43)}`;

// 纯 JS 生成带多个 SAN 的自签名 X.509v3 ECDSA 证书，跨平台（macOS / Linux / Windows）不依赖 openssl CLI。
function makeSelfSignedCert(dnsNames) {
  const names = Array.isArray(dnsNames) ? dnsNames : [dnsNames];
  const len = (n) => (n < 0x80 ? Buffer.from([n]) : n < 0x100 ? Buffer.from([0x81, n]) : Buffer.from([0x82, n >> 8, n & 0xff]));
  const tag = (t, ...parts) => {
    const b = Buffer.concat(parts);
    return Buffer.concat([Buffer.from([t]), len(b.length), b]);
  };
  const seq = (...p) => tag(0x30, ...p);
  const set = (...p) => tag(0x31, ...p);
  const int = (buf) => tag(0x02, (buf[0] & 0x80) ? Buffer.concat([Buffer.from([0]), buf]) : buf);
  const bitStr = (buf) => tag(0x03, Buffer.from([0]), buf);
  const octStr = (buf) => tag(0x04, buf);
  const oid = (bytes) => tag(0x06, Buffer.from(bytes));
  const utf8 = (s) => tag(0x0c, Buffer.from(s, 'utf8'));
  const utcTime = (d) => tag(0x17, Buffer.from(`${d.toISOString().replace(/[-:T]/g, '').slice(2, 14)}Z`, 'ascii'));

  const { privateKey, publicKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const spki = publicKey.export({ type: 'spki', format: 'der' });
  const ecdsaSha256 = seq(oid([0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02]));
  const cn = seq(set(seq(oid([0x55, 0x04, 0x03]), utf8(names[0]))));
  const now = Date.now();
  const validity = seq(utcTime(new Date(now - 60_000)), utcTime(new Date(now + 3600_000)));
  const bcExt = seq(oid([0x55, 0x1d, 0x13]), Buffer.from([0x01, 0x01, 0xff]), octStr(seq(Buffer.from([0x01, 0x01, 0xff]))));
  const sanExt = seq(oid([0x55, 0x1d, 0x11]), octStr(seq(...names.map((n) => tag(0x82, Buffer.from(n, 'ascii'))))));
  const tbs = seq(
    tag(0xa0, int(Buffer.from([2]))),
    int(crypto.randomBytes(8)),
    ecdsaSha256,
    cn,
    validity,
    cn,
    spki,
    tag(0xa3, seq(bcExt, sanExt)),
  );
  const sig = crypto.sign('sha256', tbs, privateKey);
  const certDer = seq(tbs, ecdsaSha256, bitStr(sig));
  const cert = `-----BEGIN CERTIFICATE-----\n${certDer.toString('base64').match(/.{1,64}/g).join('\n')}\n-----END CERTIFICATE-----\n`;
  const key = privateKey.export({ type: 'pkcs8', format: 'pem' });
  return { key, cert };
}

function cleanEnv(extra = {}) {
  const env = { ...process.env };
  for (const k of [
    'HTTP_PROXY', 'http_proxy', 'HTTPS_PROXY', 'https_proxy',
    'ALL_PROXY', 'all_proxy', 'NO_PROXY', 'no_proxy',
    'NODE_USE_ENV_PROXY', 'FUSHI_DECISIONS_TOKEN', 'FUSHI_DECISIONS_URL',
    'ADMIN_USER', 'ADMIN_PASS', 'LEADERBOARD_URL',
  ]) {
    delete env[k];
  }
  return { ...env, ...extra };
}

function listen(server) {
  return new Promise((resolve) => server.listen(0, '127.0.0.1', () => resolve(server.address().port)));
}

function closeServer(server) {
  return new Promise((resolve) => {
    server.closeAllConnections?.();
    server.close(() => resolve());
  });
}

function readStream(req) {
  return new Promise((resolve, reject) => {
    const chunks = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });
}

describe('env_proxy 配置解析与 NO_PROXY 匹配', () => {
  it('未设置代理或仅为空白字符串时返回 null，envFetch / enableEnvProxy / wranglerProxyEnv 均不改动原行为', () => {
    expect(resolveProxyConfig({})).toBeNull();
    expect(resolveProxyConfig({ HTTPS_PROXY: '   ', HTTP_PROXY: '', ALL_PROXY: '\t' })).toBeNull();
    const sentinel = () => {};
    expect(envFetch({}, sentinel)).toBe(sentinel);
    const restore = enableEnvProxy({});
    expect(typeof restore).toBe('function');
    restore();
    const raw = { FOO: '1' };
    expect(wranglerProxyEnv(raw)).toBe(raw);
  });

  it('环境变量优先级：小写优先于大写，空小写回退到大写；ALL_PROXY 仅补全 http/https 协议', () => {
    expect(resolveProxyConfig({
      HTTPS_PROXY: 'http://upper:8080',
      https_proxy: 'http://lower:8081',
      HTTP_PROXY: 'http://upper-http:8082',
      http_proxy: '  ',
      NO_PROXY: 'a.test',
      no_proxy: 'b.test',
    })).toEqual({
      httpProxy: 'http://upper-http:8082/',
      httpsProxy: 'http://lower:8081/',
      noProxy: 'b.test',
    });

    expect(resolveProxyConfig({ ALL_PROXY: 'http://127.0.0.1:7890' })).toEqual({
      httpProxy: 'http://127.0.0.1:7890/',
      httpsProxy: 'http://127.0.0.1:7890/',
      noProxy: '',
    });

    // 常见的 Clash/Surge 环境同时设 HTTPS_PROXY=http:// 与 ALL_PROXY=socks5://：不能覆盖 HTTP_PROXY 或报错。
    expect(resolveProxyConfig({
      HTTPS_PROXY: 'http://127.0.0.1:7890',
      ALL_PROXY: 'socks5://127.0.0.1:7891',
    })).toEqual({
      httpProxy: null,
      httpsProxy: 'http://127.0.0.1:7890/',
      noProxy: '',
    });

    expect(resolveProxyConfig({ ALL_PROXY: 'socks5://127.0.0.1:7891' })).toBeNull();
  });

  it('省略协议的 host:port 自动补 http://；非法代理地址或不支持协议报错并脱敏凭据', () => {
    expect(resolveProxyConfig({ HTTPS_PROXY: '127.0.0.1:7890' })).toEqual({
      httpProxy: null,
      httpsProxy: 'http://127.0.0.1:7890/',
      noProxy: '',
    });
    expect(resolveProxyConfig({ HTTP_PROXY: '[::1]:7890' })).toEqual({
      httpProxy: 'http://[::1]:7890/',
      httpsProxy: null,
      noProxy: '',
    });
    expect(() => resolveProxyConfig({ HTTPS_PROXY: 'http://alice:topsecret@:bad' })).toThrow(/无效的代理地址/);
    try {
      resolveProxyConfig({ HTTPS_PROXY: 'http://alice:topsecret@:bad' });
    } catch (e) {
      expect(e.message).not.toContain('topsecret');
      expect(e.message).toContain('***@');
    }
    expect(() => resolveProxyConfig({ HTTPS_PROXY: 'ftp://127.0.0.1:21' })).toThrow(/不支持的代理协议/);
  });

  it('NO_PROXY 匹配：通配符、精确主机、子域名、端口与 IPv6', () => {
    expect(shouldBypassProxy('https://rank.fushi.moe/v1/decisions', '*')).toBe(true);
    expect(shouldBypassProxy('http://127.0.0.1:8080/x', 'localhost, 127.0.0.1')).toBe(true);
    expect(shouldBypassProxy('https://rank.fushi.moe/x', '.fushi.moe')).toBe(true);
    expect(shouldBypassProxy('https://fushi.moe/x', '.fushi.moe')).toBe(true);
    expect(shouldBypassProxy('https://notfushi.moe/x', 'fushi.moe')).toBe(false);
    expect(shouldBypassProxy('https://rank.fushi.moe:8443/x', 'rank.fushi.moe:8443')).toBe(true);
    expect(shouldBypassProxy('https://rank.fushi.moe/x', 'rank.fushi.moe:8443')).toBe(false);
    expect(shouldBypassProxy('https://rank.fushi.moe/x', 'rank.fushi.moe:443')).toBe(true);
    expect(shouldBypassProxy('http://[::1]:8787/x', '[::1]:8787')).toBe(true);
    expect(shouldBypassProxy('http://[::1]:9000/x', '[::1]:8787')).toBe(false);
    expect(shouldBypassProxy('http://[::1]:9000/x', '::1')).toBe(true);
  });

  it('pickProxyForUrl：仅 HTTPS_PROXY 不拦 http；仅 HTTP_PROXY 同时服务 http 与 https；NO_PROXY 绕过', () => {
    const onlyHttps = resolveProxyConfig({ HTTPS_PROXY: 'http://p:1' });
    expect(pickProxyForUrl(onlyHttps, 'https://rank.fushi.moe/x')).toBe('http://p:1/');
    expect(pickProxyForUrl(onlyHttps, 'http://rank.fushi.moe/x')).toBeNull();

    const onlyHttp = resolveProxyConfig({ HTTP_PROXY: 'http://p:2', NO_PROXY: 'localhost' });
    expect(pickProxyForUrl(onlyHttp, 'http://rank.fushi.moe/x')).toBe('http://p:2/');
    expect(pickProxyForUrl(onlyHttp, 'https://rank.fushi.moe/x')).toBe('http://p:2/');
    expect(pickProxyForUrl(onlyHttp, 'http://localhost:8787/x')).toBeNull();
  });

  it('wranglerProxyEnv：为仅设 ALL_PROXY 或无协议代理补齐标准变量，其余场景原样返回', () => {
    const explicit = { HTTPS_PROXY: 'http://127.0.0.1:7890' };
    expect(wranglerProxyEnv(explicit)).toBe(explicit);

    const fromAll = wranglerProxyEnv({ ALL_PROXY: 'http://127.0.0.1:7890' });
    expect(fromAll.HTTPS_PROXY).toBe('http://127.0.0.1:7890/');
    expect(fromAll.HTTP_PROXY).toBe('http://127.0.0.1:7890/');

    const schemelessLower = wranglerProxyEnv({ https_proxy: '127.0.0.1:7890' });
    expect(schemelessLower.HTTPS_PROXY).toBe('http://127.0.0.1:7890/');
    expect(schemelessLower.https_proxy).toBe('http://127.0.0.1:7890/');
  });

  it('supportsNativeHttpForwardProxy：区分 undici < 8.7（Node 24 LTS）与 >= 8.7（Node 26+）', () => {
    expect(supportsNativeHttpForwardProxy('7.20.0')).toBe(false);
    expect(supportsNativeHttpForwardProxy('8.6.9')).toBe(false);
    expect(supportsNativeHttpForwardProxy('8.7.0')).toBe(true);
    expect(supportsNativeHttpForwardProxy('8.12.4')).toBe(true);
    expect(supportsNativeHttpForwardProxy('9.0.0')).toBe(true);
    expect(supportsNativeHttpForwardProxy(null)).toBe(false);
    expect(supportsNativeHttpForwardProxy('')).toBe(false);
    expect(supportsNativeHttpForwardProxy('invalid')).toBe(false);
  });

  it('wrangler.mjs 子进程透传 wranglerProxyEnv 且校验命令参数白名单', () => {
    const dir = mkdtempSync(join(tmpdir(), 'fushi-wrangler-proxy-'));
    try {
      const binDir = join(dir, 'node_modules', 'wrangler', 'bin');
      mkdirSync(binDir, { recursive: true });
      writeFileSync(join(binDir, 'wrangler.js'), '', 'utf8');
      writeFileSync(join(dir, 'wrangler.toml'), 'name = "fushi-leaderboard"\n', 'utf8');

      let seenOpts = null;
      const out = wrangler(
        ['d1', 'execute', 'fushi-leaderboard', '--remote', '--json', '--command', 'SELECT 1'],
        {
          serviceDir: dir,
          env: { ALL_PROXY: 'http://127.0.0.1:7890' },
          spawn: (_cmd, _argv, opts) => {
            seenOpts = opts;
            return { status: 0, stdout: '[{"results":[]}]', stderr: '' };
          },
        },
      );
      expect(out).toBe('[{"results":[]}]');
      expect(seenOpts.shell).toBe(false);
      expect(seenOpts.env.HTTPS_PROXY).toBe('http://127.0.0.1:7890/');
      expect(seenOpts.env.HTTP_PROXY).toBe('http://127.0.0.1:7890/');
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }

    expect(() => validateWranglerArgs(['deploy'])).toThrow(/至少包含子命令/);
    expect(() => validateWranglerArgs(['deploy', 'worker'])).toThrow(/不允许的 wrangler 子命令/);
    expect(() => validateWranglerArgs(['d1', 'execute', '--injected'])).toThrow(/非法的 wrangler 参数/);
    expect(() => validateWranglerArgs(['d1', 'execute', 'fushi-leaderboard', '--evil-flag'])).toThrow(/不允许的 wrangler 选项/);
    expect(() => validateWranglerArgs(['r2', 'object', 'get', '--bad-key'])).toThrow(/非法的 wrangler 参数/);
    expect(() => validateWranglerArgs(['deployments', 'status', '--config'])).toThrow(/缺少取值/);
    expect(() => validateWranglerArgs(['deployments', 'status', '--config', 'a\0b'])).toThrow(/非法的 wrangler 参数/);
  });
});

describe('真实本地代理 + HTTP / HTTPS 上游集成测试', () => {
  let tmpDir;
  let caFile;
  let certPem;
  let httpUpstream;
  let httpUpstreamPort;
  let httpsUpstream;
  let httpsUpstreamPort;
  let proxyServer;
  let proxyPort;
  const proxyEvents = [];
  const upstreamHits = [];
  const openSockets = new Set();

  const sampleItems = [
    { id: 'pr6338', kind: 'issue', title: '代理环境拍板', ask: '是否走代理', rec: 'do', state: 'open', verdict: 'do', verdict_at: 1, notes: [] },
  ];

  beforeAll(async () => {
    tmpDir = mkdtempSync(join(tmpdir(), 'fushi-env-proxy-'));
    const { key, cert } = makeSelfSignedCert(['decisions.invalid', 'api.cloudflare.com']);
    certPem = cert;
    caFile = join(tmpDir, 'ca.pem');
    writeFileSync(caFile, cert, 'utf8');

    const handleApi = async (req, res) => {
      const body = await readStream(req);
      upstreamHits.push({ method: req.method, url: req.url, auth: req.headers.authorization || null, bodyLen: body.length });

      if (req.url === '/no-content') {
        res.writeHead(204, { Connection: 'close' });
        res.end();
        return;
      }
      if (req.url === '/redirect-cross') {
        res.writeHead(302, { Location: `http://127.0.0.1:${httpUpstreamPort}/echo-auth`, Connection: 'close' });
        res.end();
        return;
      }
      if (req.url === '/echo-auth') {
        res.writeHead(200, { 'Content-Type': 'application/json', Connection: 'close' });
        res.end(JSON.stringify({ auth: req.headers.authorization || null }));
        return;
      }
      if (req.url === '/v1/decisions' && req.method === 'GET') {
        if (req.headers.authorization !== `Bearer ${REAL_TOKEN}`) {
          res.writeHead(401, { 'Content-Type': 'application/json', Connection: 'close' });
          res.end(JSON.stringify({ error: 'bad_decision_key' }));
          return;
        }
        res.writeHead(200, { 'Content-Type': 'application/json', Connection: 'close' });
        res.end(JSON.stringify({ items: sampleItems }));
        return;
      }
      if (req.url === '/v1/decisions/pr6338/notes' && req.method === 'POST') {
        if (req.headers.authorization !== `Bearer ${REAL_TOKEN}`) {
          res.writeHead(401, { 'Content-Type': 'application/json', Connection: 'close' });
          res.end(JSON.stringify({ error: 'bad_decision_key' }));
          return;
        }
        res.writeHead(200, { 'Content-Type': 'application/json', Connection: 'close' });
        res.end(JSON.stringify({ ok: true, received: JSON.parse(body.toString('utf8')) }));
        return;
      }
      if (req.url === '/v1/decisions/pr6338/files/0' && req.method === 'GET') {
        res.writeHead(200, { 'Content-Type': 'application/octet-stream', Connection: 'close' });
        res.end(Buffer.from([0x89, 0x50, 0x4e, 0x47]));
        return;
      }
      if (req.url?.includes('/d1/database/') && req.method === 'POST') {
        res.writeHead(200, { 'Content-Type': 'application/json', Connection: 'close' });
        res.end(JSON.stringify({ success: true, result: [{ results: [{ id: 'fb1' }] }] }));
        return;
      }
      if (req.url === '/v1/admin/srs-donations' && req.method === 'GET') {
        res.writeHead(200, { 'Content-Type': 'application/json', Connection: 'close' });
        res.end(JSON.stringify({ totalDonors: 1, feeds: [] }));
        return;
      }
      if (req.url === '/v1/admin/srs-donations/content' && req.method === 'GET') {
        res.writeHead(200, { 'Content-Type': 'application/json', Connection: 'close' });
        res.end(JSON.stringify({ format: 'fushi-srs-donation-content', files: [], withdrawn: [] }));
        return;
      }
      res.writeHead(404, { 'Content-Type': 'application/json', Connection: 'close' });
      res.end(JSON.stringify({ error: 'not_found' }));
    };

    // 上游 HTTP 服务：只认 REAL_TOKEN，收到占位符密钥（绕过代理直连）就回 401 bad_decision_key。
    httpUpstream = http.createServer(handleApi);
    httpUpstreamPort = await listen(httpUpstream);

    // 上游 HTTPS 服务：仅经代理 CONNECT 隧道可达。
    httpsUpstream = https.createServer({ key, cert }, handleApi);
    httpsUpstreamPort = await listen(httpsUpstream);

    // 本地模拟代理：HTTP 请求把占位符密钥换成真密钥再转发；HTTPS CONNECT 隧道转到本地 httpsUpstream。
    proxyServer = http.createServer((req, res) => {
      proxyEvents.push({ type: 'http', url: req.url, auth: req.headers['proxy-authorization'] || null });
      const target = new URL(req.url);
      const headers = { ...req.headers };
      delete headers['proxy-authorization'];
      if (headers.authorization === `Bearer ${PLACEHOLDER_TOKEN}`) {
        headers.authorization = `Bearer ${REAL_TOKEN}`;
      }
      const up = http.request({
        host: target.hostname,
        port: Number(target.port || 80),
        method: req.method,
        path: target.pathname + target.search,
        headers,
        agent: false,
      }, (upRes) => {
        res.writeHead(upRes.statusCode, upRes.headers);
        upRes.pipe(res);
      });
      up.on('error', (err) => {
        res.writeHead(502);
        res.end(err.message);
      });
      req.pipe(up);
    });
    proxyServer.on('connect', (req, clientSocket, head) => {
      proxyEvents.push({ type: 'connect', target: req.url, auth: req.headers['proxy-authorization'] || null });
      if (req.url === 'reject.invalid:443') {
        clientSocket.end('HTTP/1.1 407 Proxy Authentication Required\r\n\r\n');
        return;
      }
      // 只对已知 443 HTTPS 上游建隧道，拒绝非 443 端口的 CONNECT（贴近 Squid 等标准正向代理行为，
      // 也能防止纯 HTTP 请求误走 CONNECT 时被盲转到 TLS 端口）。
      if (req.url !== 'decisions.invalid:443' && req.url !== 'api.cloudflare.com:443') {
        clientSocket.end('HTTP/1.1 403 Forbidden\r\n\r\n');
        return;
      }
      openSockets.add(clientSocket);
      clientSocket.once('close', () => openSockets.delete(clientSocket));
      const upstreamSocket = net.connect(httpsUpstreamPort, '127.0.0.1', () => {
        clientSocket.write('HTTP/1.1 200 Connection Established\r\n\r\n');
        if (head?.length) upstreamSocket.write(head);
        upstreamSocket.pipe(clientSocket);
        clientSocket.pipe(upstreamSocket);
      });
      openSockets.add(upstreamSocket);
      upstreamSocket.once('close', () => openSockets.delete(upstreamSocket));
      upstreamSocket.on('error', () => clientSocket.destroy());
      clientSocket.on('error', () => upstreamSocket.destroy());
    });
    proxyPort = await listen(proxyServer);
  });

  afterAll(async () => {
    for (const s of openSockets) s.destroy();
    openSockets.clear();
    await Promise.all([closeServer(proxyServer), closeServer(httpUpstream), closeServer(httpsUpstream)]);
    rmSync(tmpDir, { recursive: true, force: true });
  });

  it('decisions.mjs CLI：HTTP_PROXY 环境下默认 node 自动走代理，不再触发 401 bad_decision_key', async () => {
    proxyEvents.length = 0;
    const { stdout } = await execFileAsync(process.execPath, [DECISIONS_SCRIPT, 'list', '--raw'], {
      env: cleanEnv({
        FUSHI_DECISIONS_TOKEN: PLACEHOLDER_TOKEN,
        FUSHI_DECISIONS_URL: `http://127.0.0.1:${httpUpstreamPort}`,
        HTTP_PROXY: `http://127.0.0.1:${proxyPort}`,
      }),
    });
    const rows = JSON.parse(stdout);
    expect(rows.map((r) => r.id)).toEqual(['pr6338']);
    expect(proxyEvents.some((e) => e.type === 'http')).toBe(true);
  }, 30_000);

  it('decisions.mjs CLI：HTTPS_PROXY / https_proxy / ALL_PROXY / 无协议地址均自动经 CONNECT 隧道走代理', async () => {
    proxyEvents.length = 0;
    const cases = [
      { HTTPS_PROXY: `http://127.0.0.1:${proxyPort}` },
      { https_proxy: `http://127.0.0.1:${proxyPort}` },
      { ALL_PROXY: `http://127.0.0.1:${proxyPort}` },
      { HTTPS_PROXY: `127.0.0.1:${proxyPort}` },
    ];
    const results = await Promise.all(cases.map((envPatch) => execFileAsync(
      process.execPath,
      [DECISIONS_SCRIPT, 'list', '--raw'],
      {
        env: cleanEnv({
          FUSHI_DECISIONS_TOKEN: REAL_TOKEN,
          FUSHI_DECISIONS_URL: 'https://decisions.invalid',
          NODE_EXTRA_CA_CERTS: caFile,
          ...envPatch,
        }),
      },
    )));
    for (const { stdout } of results) {
      expect(JSON.parse(stdout).map((r) => r.id)).toEqual(['pr6338']);
    }
    expect(proxyEvents.filter((e) => e.type === 'connect' && e.target === 'decisions.invalid:443')).toHaveLength(cases.length);
  }, 60_000);

  it('decisions.mjs CLI：未设代理或命中 NO_PROXY 时直连不变', async () => {
    proxyEvents.length = 0;
    const [direct, bypassed] = await Promise.all([
      execFileAsync(process.execPath, [DECISIONS_SCRIPT, 'list', '--raw'], {
        env: cleanEnv({
          FUSHI_DECISIONS_TOKEN: REAL_TOKEN,
          FUSHI_DECISIONS_URL: `http://127.0.0.1:${httpUpstreamPort}`,
        }),
      }),
      execFileAsync(process.execPath, [DECISIONS_SCRIPT, 'list', '--raw'], {
        env: cleanEnv({
          FUSHI_DECISIONS_TOKEN: REAL_TOKEN,
          FUSHI_DECISIONS_URL: `http://127.0.0.1:${httpUpstreamPort}`,
          HTTP_PROXY: `http://127.0.0.1:${proxyPort}`,
          NO_PROXY: '127.0.0.1,localhost',
        }),
      }),
    ]);
    expect(JSON.parse(direct.stdout).map((r) => r.id)).toEqual(['pr6338']);
    expect(JSON.parse(bypassed.stdout).map((r) => r.id)).toEqual(['pr6338']);
    expect(proxyEvents).toEqual([]);
  }, 30_000);

  it('同类脚本 srs_donation_feed.mjs CLI 在 HTTPS_PROXY 环境下自动走代理', async () => {
    proxyEvents.length = 0;
    const { stdout } = await execFileAsync(process.execPath, [FEED_SCRIPT, 'stats', '--base', 'https://decisions.invalid'], {
      env: cleanEnv({
        ADMIN_USER: 'admin',
        ADMIN_PASS: 'pw',
        HTTPS_PROXY: `http://127.0.0.1:${proxyPort}`,
        NODE_EXTRA_CA_CERTS: caFile,
      }),
    });
    expect(JSON.parse(stdout)).toEqual({ totalDonors: 1, feeds: [] });
    expect(proxyEvents.some((e) => e.type === 'connect' && e.target === 'decisions.invalid:443')).toBe(true);
  }, 30_000);

  it('pickBackend / pullContent / throughApi 按作用域遵循传入的 env 代理配置而不污染全局', async () => {
    proxyEvents.length = 0;
    const backend = pickBackend({}, {
      FUSHI_DECISIONS_TOKEN: PLACEHOLDER_TOKEN,
      FUSHI_DECISIONS_URL: `http://127.0.0.1:${httpUpstreamPort}`,
      HTTP_PROXY: `http://alice:pw@127.0.0.1:${proxyPort}`,
    });
    const { rows } = await backend.loadStage('action');
    expect(rows.map((r) => r.id)).toEqual(['pr6338']);
    await backend.note('pr6338', '通过代理留言');
    const dlPath = join(tmpDir, 'bin.png');
    await backend.download('pr6338', 0, {}, dlPath);
    expect([...readFileSync(dlPath)]).toEqual([0x89, 0x50, 0x4e, 0x47]);
    const expectedProxyAuth = `Basic ${Buffer.from('alice:pw').toString('base64')}`;
    expect(proxyEvents.every((e) => e.type === 'http' && e.auth === expectedProxyAuth)).toBe(true);

    // pullContent 使用 envFetch 默认读取 process.env 或传入代理 fetch
    const outDir = join(tmpDir, 'donations');
    const cfg = resolveProxyConfig({ HTTPS_PROXY: `http://127.0.0.1:${proxyPort}` });
    const tlsProxyFetch = createProxyFetch(cfg, globalThis.fetch, { tls: { ca: certPem } });
    const pulled = await pullContent({ out: outDir, base: 'https://decisions.invalid', auth: 'Basic YTpj', fetchFn: tlsProxyFetch });
    expect(pulled).toEqual({ downloaded: [], removed: [], failed: [], unchanged: 0 });

    // throughApi 默认 fetchIt = envFetch(env)：即使不手传 fetchIt，设了 HTTPS_PROXY 也会发 CONNECT 到代理
    proxyEvents.length = 0;
    const d1DefaultFetch = throughApi({
      CLOUDFLARE_ACCOUNT_ID: 'acc1',
      CLOUDFLARE_API_TOKEN: 'tok1',
      HTTPS_PROXY: `http://127.0.0.1:${proxyPort}`,
    });
    // 进程内未设 NODE_EXTRA_CA_CERTS，TLS 校验会拒绝自签名证书，但 CONNECT 必须先到达代理而非直连外网。
    await expect(d1DefaultFetch.read('SELECT 1')).rejects.toThrow();
    expect(proxyEvents.some((e) => e.type === 'connect' && e.target === 'api.cloudflare.com:443')).toBe(true);

    // 注入信任测试 CA 的代理 fetch，验证端到端读写完整成功
    proxyEvents.length = 0;
    const d1Api = throughApi({
      CLOUDFLARE_ACCOUNT_ID: 'acc1',
      CLOUDFLARE_API_TOKEN: 'tok1',
    }, tlsProxyFetch);
    expect(await d1Api.read('SELECT 1')).toEqual([{ id: 'fb1' }]);
    expect(proxyEvents.some((e) => e.type === 'connect' && e.target === 'api.cloudflare.com:443')).toBe(true);
  });

  it('createProxyFetch（Node < 24.14 回退路径）：HTTPS CONNECT + 代理鉴权 + 204 + 重定向去鉴权 + 失败报错 + AbortSignal', async () => {
    const cfg = resolveProxyConfig({
      HTTP_PROXY: `http://u:s3cr3t@127.0.0.1:${proxyPort}`,
      HTTPS_PROXY: `http://u:s3cr3t@127.0.0.1:${proxyPort}`,
      NO_PROXY: 'bypass.invalid',
    });
    const pFetch = createProxyFetch(cfg, globalThis.fetch, { tls: { ca: certPem } });
    const expectedAuth = `Basic ${Buffer.from('u:s3cr3t').toString('base64')}`;

    // HTTPS POST JSON 经 CONNECT 隧道 + Proxy-Authorization
    proxyEvents.length = 0;
    const postRes = await pFetch('https://decisions.invalid/v1/decisions/pr6338/notes', {
      method: 'POST',
      headers: { Authorization: `Bearer ${REAL_TOKEN}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({ text: 'hello' }),
    });
    expect(postRes.status).toBe(200);
    expect(await postRes.json()).toEqual({ ok: true, received: { text: 'hello' } });
    expect(proxyEvents[0]).toEqual({ type: 'connect', target: 'decisions.invalid:443', auth: expectedAuth });

    // 204 No Content（null body）
    const emptyRes = await pFetch('https://decisions.invalid/no-content');
    expect(emptyRes.status).toBe(204);
    expect(await emptyRes.text()).toBe('');

    // 跨源重定向自动剥离 Authorization 头；redirect: manual 保持 302 不跟
    const manualRes = await pFetch('https://decisions.invalid/redirect-cross', {
      headers: { Authorization: `Bearer ${REAL_TOKEN}` },
      redirect: 'manual',
    });
    expect(manualRes.status).toBe(302);
    const followedRes = await pFetch('https://decisions.invalid/redirect-cross', {
      headers: { Authorization: `Bearer ${REAL_TOKEN}` },
    });
    expect(await followedRes.json()).toEqual({ auth: null });

    // 代理拒绝 CONNECT → 明确报错，不吞异常
    await expect(pFetch('https://reject.invalid/v1/decisions')).rejects.toThrow(/代理 CONNECT 失败：HTTP 407/);

    // 已中止的 AbortSignal 立即拒绝
    const ac = new AbortController();
    ac.abort(new Error('cancelled'));
    await expect(pFetch('https://decisions.invalid/v1/decisions', { signal: ac.signal })).rejects.toThrow('cancelled');

    // NO_PROXY 命中时委托给 baseFetch
    let directCalled = null;
    const scoped = createProxyFetch(cfg, async (url) => {
      directCalled = String(url);
      return Response.json({ ok: true });
    });
    await scoped('https://bypass.invalid/ping');
    expect(directCalled).toBe('https://bypass.invalid/ping');
  });

  it('enableEnvProxy 原生路径（含 Node 24 / undici 7.x 兼容分支）与回退路径均可启用并干净还原', async () => {
    const proxyEnvKeys = ['HTTP_PROXY', 'http_proxy', 'HTTPS_PROXY', 'https_proxy', 'ALL_PROXY', 'all_proxy', 'NO_PROXY', 'no_proxy'];
    const savedEnv = Object.fromEntries(proxyEnvKeys.map((k) => [k, process.env[k]]));
    for (const k of proxyEnvKeys) delete process.env[k];
    const before = globalThis.fetch;

    try {
      // 回退路径（preferNative: false）
      const restoreFallback = enableEnvProxy({ HTTP_PROXY: `http://127.0.0.1:${proxyPort}` }, { preferNative: false });
      try {
        expect(globalThis.fetch).not.toBe(before);
        expect(envFetch({ HTTP_PROXY: `http://127.0.0.1:${proxyPort}` })).toBe(globalThis.fetch);
        proxyEvents.length = 0;
        const res = await fetch(`http://127.0.0.1:${httpUpstreamPort}/v1/decisions`, {
          headers: { Authorization: `Bearer ${PLACEHOLDER_TOKEN}` },
        });
        expect(res.status).toBe(200);
        expect(proxyEvents.some((e) => e.type === 'http')).toBe(true);
      } finally {
        restoreFallback();
      }
      expect(globalThis.fetch).toBe(before);

      // Node 24 LTS（undici < 8.7）兼容路径：http:// 走 RFC 9112 正向转发（不发 CONNECT），https:// 仍走原生 CONNECT
      const restoreUndici7 = enableEnvProxy(
        { HTTP_PROXY: `http://127.0.0.1:${proxyPort}` },
        { undiciVersion: '7.20.0' },
      );
      try {
        proxyEvents.length = 0;
        const res = await fetch(`http://127.0.0.1:${httpUpstreamPort}/v1/decisions`, {
          headers: { Authorization: `Bearer ${PLACEHOLDER_TOKEN}` },
        });
        expect(res.status).toBe(200);
        expect(proxyEvents.some((e) => e.type === 'http')).toBe(true);
        expect(proxyEvents.some((e) => e.type === 'connect')).toBe(false);

        // https:// 仍经原生 http.setGlobalProxyFromEnv 发 CONNECT 到代理（进程未挂自签 CA 会在 TLS 阶段报错，但 CONNECT 先到代理）
        proxyEvents.length = 0;
        await expect(fetch('https://decisions.invalid/v1/decisions')).rejects.toThrow();
        expect(proxyEvents.some((e) => e.type === 'connect' && e.target === 'decisions.invalid:443')).toBe(true);
      } finally {
        restoreUndici7();
      }
      expect(globalThis.fetch).toBe(before);

      // 原生路径（当前运行时），且宿主 process.env.NO_PROXY 不得泄漏到显式传入的代理配置
      process.env.NO_PROXY = '127.0.0.1';
      const restoreNative = enableEnvProxy({ HTTP_PROXY: `http://127.0.0.1:${proxyPort}` });
      try {
        proxyEvents.length = 0;
        const res = await fetch(`http://127.0.0.1:${httpUpstreamPort}/v1/decisions`, {
          headers: { Authorization: `Bearer ${PLACEHOLDER_TOKEN}` },
        });
        expect(res.status).toBe(200);
        expect(proxyEvents.some((e) => e.type === 'http')).toBe(true);
      } finally {
        restoreNative();
        delete process.env.NO_PROXY;
      }
      expect(globalThis.fetch).toBe(before);

      // 还原后直连（带占位符密钥 → 401 bad_decision_key）
      proxyEvents.length = 0;
      const afterRestore = await fetch(`http://127.0.0.1:${httpUpstreamPort}/v1/decisions`, {
        headers: { Authorization: `Bearer ${PLACEHOLDER_TOKEN}` },
      });
      expect(afterRestore.status).toBe(401);
      expect(proxyEvents).toEqual([]);
    } finally {
      for (const k of proxyEnvKeys) {
        if (savedEnv[k] === undefined) delete process.env[k];
        else process.env[k] = savedEnv[k];
      }
    }
  });
});

describe('按类守卫：services/leaderboard/scripts/*.mjs 禁止绕过 env_proxy 裸用 fetch', () => {
  it('所有调用 HTTP fetch 的脚本必须接入 env_proxy.mjs（含 CLI 入口启用）', () => {
    const scripts = readdirSync(SCRIPTS_DIR).filter((f) => f.endsWith('.mjs') && f !== 'env_proxy.mjs');
    const bareFetchOffenders = [];
    const missingCliEnable = [];

    for (const file of scripts) {
      const src = readFileSync(join(SCRIPTS_DIR, file), 'utf8');
      // 去注释后检查是否存在裸 fetch(...) / = fetch / = globalThis.fetch
      const code = src.replace(/\/\*[\s\S]*?\*\//g, '').replace(/\/\/.*$/gm, '');
      const hasBareFetch = /\b(?:globalThis\.)?fetch\s*\(/.test(code) || /=\s*(?:globalThis\.)?fetch\b/.test(code);
      if (hasBareFetch) bareFetchOffenders.push(file);
      if (/\benvFetch\b/.test(code) && /\bimport\.meta\.url\b/.test(code) && !/\benableEnvProxy\s*\(/.test(code)) {
        missingCliEnable.push(file);
      }
    }

    expect(bareFetchOffenders, '发现绕过 env_proxy.mjs 直接调用 fetch 的脚本').toEqual([]);
    expect(missingCliEnable, '使用 envFetch 的 CLI 脚本入口必须调用 enableEnvProxy()').toEqual([]);
  });
});
