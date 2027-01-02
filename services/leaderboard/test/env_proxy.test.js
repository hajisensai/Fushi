// 命令行脚本走环境代理（tool/env_proxy.mjs，Issue #6338）：设了 HTTPS_PROXY / HTTP_PROXY / ALL_PROXY（及小写）时
// 默认 node 执行就走代理；没设或命中 NO_PROXY 时直连。末尾两条按类守卫：会发 HTTP 的脚本入口必须是 runCli，
// 计划任务的安装脚本必须带齐上传脚本 import 的模块。
import crypto from 'node:crypto';
import { execFile, spawn } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import http from 'node:http';
import https from 'node:https';
import net from 'node:net';
import { tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { promisify } from 'node:util';
import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';
import { proxiedEnv, relaunchEnv, resolveProxy } from '../../../tool/env_proxy.mjs';
import { wrangler } from '../scripts/wrangler.mjs';
import { importsOf, stripComments } from './repo_sources.js';

const execFileAsync = promisify(execFile);
const SCRIPTS_DIR = fileURLToPath(new URL('../scripts/', import.meta.url));
const ENV_PROXY = fileURLToPath(new URL('../../../tool/env_proxy.mjs', import.meta.url));
const TOOL_DIR = dirname(ENV_PROXY);
const DECISIONS_SCRIPT = join(SCRIPTS_DIR, 'decisions.mjs');
const FEED_SCRIPT = join(SCRIPTS_DIR, 'srs_donation_feed.mjs');
const TOKEN = `fdk_${'r'.repeat(43)}`;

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

describe('代理变量的规整', () => {
  it('没设或只有空白 → 不算设了代理，环境原样返回、不重启', () => {
    for (const env of [{ FOO: '1' }, { HTTPS_PROXY: '   ', HTTP_PROXY: '', ALL_PROXY: '\t' }]) {
      expect(resolveProxy(env)).toBeNull();
      expect(proxiedEnv(env)).toBe(env);
      expect(relaunchEnv(env, [])).toBeNull();
    }
  });

  it('小写优先于大写，空小写不挡大写；省略协议补 http://', () => {
    expect(resolveProxy({
      HTTPS_PROXY: 'http://upper:8080', https_proxy: 'http://lower:8081',
      HTTP_PROXY: 'upper-http:8082', http_proxy: '  ',
      NO_PROXY: 'a.test', no_proxy: 'b.test',
    })).toEqual({ http_proxy: 'http://upper-http:8082/', https_proxy: 'http://lower:8081/', no_proxy: 'b.test' });
  });

  it('ALL_PROXY 只补没设的那一种，socks 的 ALL_PROXY 不顶掉也不报错', () => {
    expect(resolveProxy({ ALL_PROXY: 'http://p:1', HTTP_PROXY: 'http://q:2' }))
      .toEqual({ http_proxy: 'http://q:2/', https_proxy: 'http://p:1/', no_proxy: '' });
    expect(resolveProxy({ HTTPS_PROXY: 'http://p:1', ALL_PROXY: 'socks5://p:2' }))
      .toEqual({ http_proxy: '', https_proxy: 'http://p:1/', no_proxy: '' });
    expect(resolveProxy({ ALL_PROXY: 'socks5://p:2' })).toBeNull();
  });

  it('地址写错、或 HTTPS_PROXY 指着 socks → 报错说清怎么办，不带出密码', () => {
    const messageOf = (env) => {
      try {
        resolveProxy(env);
      } catch (e) {
        expect(e.input).toBeUndefined();
        return e.message;
      }
      throw new Error('没有报错');
    };
    expect(messageOf({ HTTPS_PROXY: 'http://alice:topsecret@:bad' })).toBe('无效的代理地址：http://***@:bad');
    expect(messageOf({ HTTPS_PROXY: 'alice:top/secret@h:bad' })).toBe('无效的代理地址：***@h:bad');
    expect(messageOf({ HTTPS_PROXY: 'socks5://alice:topsecret@h:1' })).toMatch(/^不支持 socks5 代理：.*http:\/\/ 代理/);
  });

  it('规整后的环境大小写同值、不留别的写法，并且再规整一次不变（重启不会没完）', () => {
    const next = proxiedEnv({ FOO: '1', Https_Proxy: 'http://stale:1', ALL_PROXY: 'p:1', https_proxy: 'q:2', NO_PROXY: 'x' });
    expect(next).toEqual({
      FOO: '1', ALL_PROXY: 'p:1',
      http_proxy: 'http://p:1/', HTTP_PROXY: 'http://p:1/',
      https_proxy: 'http://q:2/', HTTPS_PROXY: 'http://q:2/',
      no_proxy: 'x', NO_PROXY: 'x',
    });
    expect(proxiedEnv(next)).toEqual(next);
    expect(relaunchEnv(next, [])).toEqual(next);
    expect(relaunchEnv(next, ['--use-env-proxy'])).toBeNull();
    expect(relaunchEnv({ ALL_PROXY: 'p:1' }, ['--use-env-proxy'])).not.toBeNull();
  });

  it('wrangler 子进程拿到规整后的变量：只设 ALL_PROXY 时也有 HTTPS_PROXY', () => {
    const serviceDir = mkdtempSync(join(tmpdir(), 'fushi-wrangler-env-'));
    try {
      const bin = join(serviceDir, 'node_modules', 'wrangler', 'bin');
      mkdirSync(bin, { recursive: true });
      writeFileSync(join(bin, 'wrangler.js'), '');
      const seen = [];
      const spawnIt = (_cmd, _args, opts) => {
        seen.push(opts.env);
        return { status: 0, stdout: '', stderr: '' };
      };
      wrangler(['whoami'], { serviceDir, spawn: spawnIt, env: { FOO: '1', ALL_PROXY: '127.0.0.1:7890' } });
      wrangler(['whoami'], { serviceDir, spawn: spawnIt, env: { FOO: '1' } });
      expect(seen[0]).toMatchObject({ FOO: '1', HTTPS_PROXY: 'http://127.0.0.1:7890/', https_proxy: 'http://127.0.0.1:7890/' });
      expect(seen[1]).toEqual({ FOO: '1' });
    } finally {
      rmSync(serviceDir, { recursive: true, force: true });
    }
  });
});

describe('真实代理 + HTTP / HTTPS 上游', () => {
  let dir;
  let caFile;
  let upstream;
  let upstreamPort;
  let tlsUpstream;
  let tlsPort;
  let proxy;
  let proxyUrl;
  const sockets = new Set();
  /** 代理收到的每个请求：{ target: 'host:port', auth }。 */
  const seen = [];

  beforeAll(async () => {
    dir = mkdtempSync(join(tmpdir(), 'fushi-env-proxy-'));
    const { key, cert } = makeSelfSignedCert(['decisions.invalid']);
    caFile = join(dir, 'ca.pem');
    writeFileSync(caFile, cert, 'utf8');
    const handle = (req, res) => {
      const reply = (status, body) => {
        res.writeHead(status, { 'Content-Type': 'application/json', Connection: 'close' });
        res.end(JSON.stringify(body));
      };
      if (req.url === '/v1/admin/srs-donations') return reply(200, { totalDonors: 1, feeds: [] });
      if (req.headers.authorization !== `Bearer ${TOKEN}`) return reply(401, { error: 'bad_decision_key' });
      return reply(200, {
        items: [{ id: 'pr6338', kind: 'issue', title: '代理环境拍板', ask: '是否走代理', rec: 'do', state: 'open', verdict: 'do', verdict_at: 1, notes: [] }],
      });
    };
    upstream = http.createServer(handle);
    upstreamPort = await listen(upstream);
    tlsUpstream = https.createServer({ key, cert }, handle);
    tlsPort = await listen(tlsUpstream);

    // http:// 目标怎么经代理发由 Node 版本决定（24 走 CONNECT 隧道，别的版本可能是绝对 URI 转发），两种都按真代理应答。
    const note = (target, req) => seen.push({ target, auth: req.headers['proxy-authorization'] ?? null });
    proxy = http.createServer((req, res) => {
      const url = new URL(req.url);
      note(`${url.hostname}:${url.port || 80}`, req);
      const { 'proxy-authorization': _, ...headers } = req.headers;
      req.pipe(http.request(url, { method: req.method, headers, agent: false }, (up) => {
        res.writeHead(up.statusCode, up.headers);
        up.pipe(res);
      }));
    });
    proxy.on('connect', (req, client, head) => {
      note(req.url, req);
      const [host, port] = req.url.split(':');
      // *.invalid 在公网解析不出来：只有经过这里才到得了。
      const to = host.endsWith('.invalid') ? [tlsPort, '127.0.0.1'] : [Number(port), host];
      const up = net.connect(...to, () => {
        client.write('HTTP/1.1 200 Connection Established\r\n\r\n');
        up.write(head);
        up.pipe(client).pipe(up);
      });
      for (const [a, b] of [[client, up], [up, client]]) {
        sockets.add(a);
        a.on('close', () => sockets.delete(a));
        a.on('error', () => b.destroy());
      }
    });
    proxyUrl = `127.0.0.1:${await listen(proxy)}`;
  });

  afterAll(async () => {
    for (const s of sockets) s.destroy();
    await Promise.all([proxy, upstream, tlsUpstream].map(closeServer));
    rmSync(dir, { recursive: true, force: true });
  });

  beforeEach(() => {
    seen.length = 0;
  });

  const list = async (env) => {
    const { stdout } = await execFileAsync(process.execPath, [DECISIONS_SCRIPT, 'list', '--raw'], {
      env: cleanEnv({ FUSHI_DECISIONS_TOKEN: TOKEN, NODE_EXTRA_CA_CERTS: caFile, ...env }),
    });
    return JSON.parse(stdout).map((r) => r.id);
  };

  it('decisions.mjs：HTTPS_PROXY / https_proxy / ALL_PROXY / HTTP_PROXY / 省略协议 / 带账号都经代理访问 https', async () => {
    const cases = [
      { HTTPS_PROXY: `http://${proxyUrl}` },
      { https_proxy: `http://${proxyUrl}` },
      { ALL_PROXY: `http://${proxyUrl}` },
      { HTTP_PROXY: `http://${proxyUrl}` },
      { HTTPS_PROXY: proxyUrl },
      { HTTPS_PROXY: `http://alice:p%40w@${proxyUrl}` },
    ];
    const got = await Promise.all(cases.map((env) => list({ FUSHI_DECISIONS_URL: 'https://decisions.invalid', ...env })));
    expect(got).toEqual(cases.map(() => ['pr6338']));
    expect(seen.map((e) => e.target)).toEqual(cases.map(() => 'decisions.invalid:443'));
    expect(seen.filter((e) => e.auth).map((e) => e.auth)).toEqual([`Basic ${Buffer.from('alice:p@w').toString('base64')}`]);
  }, 60_000);

  it('decisions.mjs：http:// 目标经 HTTP_PROXY', async () => {
    expect(await list({ FUSHI_DECISIONS_URL: `http://127.0.0.1:${upstreamPort}`, HTTP_PROXY: `http://${proxyUrl}` })).toEqual(['pr6338']);
    expect(seen.map((e) => e.target)).toEqual([`127.0.0.1:${upstreamPort}`]);
  }, 30_000);

  it('decisions.mjs：没设代理或命中 NO_PROXY → 直连', async () => {
    const base = { FUSHI_DECISIONS_URL: `http://127.0.0.1:${upstreamPort}` };
    const got = await Promise.all([
      list(base),
      list({ ...base, HTTP_PROXY: `http://${proxyUrl}`, NO_PROXY: 'localhost,127.0.0.1' }),
    ]);
    expect(got).toEqual([['pr6338'], ['pr6338']]);
    expect(seen).toEqual([]);
  }, 30_000);

  it('同类脚本 srs_donation_feed.mjs 也经代理', async () => {
    const { stdout } = await execFileAsync(process.execPath, [FEED_SCRIPT, 'stats', '--base', 'https://decisions.invalid'], {
      env: cleanEnv({ ADMIN_USER: 'admin', ADMIN_PASS: 'pw', HTTPS_PROXY: proxyUrl, NODE_EXTRA_CA_CERTS: caFile }),
    });
    expect(JSON.parse(stdout)).toEqual({ totalDonors: 1, feeds: [] });
    expect(seen.map((e) => e.target)).toEqual(['decisions.invalid:443']);
  }, 30_000);
});

describe('runCli', () => {
  let dir;
  beforeAll(() => {
    dir = mkdtempSync(join(tmpdir(), 'fushi run cli-'));
  });
  afterAll(() => rmSync(dir, { recursive: true, force: true }));

  /** 写一个以 runCli 为入口的脚本。 */
  const script = (name, main) => {
    const file = join(dir, name);
    writeFileSync(file, `import { runCli } from ${JSON.stringify(pathToFileURL(ENV_PROXY).href)};\n`
      + `await runCli(import.meta.url, async () => { ${main} }, (e) => console.log('E:' + e.message));\n`);
    return file;
  };
  const run = (file, args, env) => new Promise((resolve) => {
    execFile(process.execPath, [file, ...args], { env: cleanEnv(env) }, (error, stdout) => resolve({ code: error?.code ?? 0, stdout }));
  });

  it('直接跑与为代理重启后：参数、退出码、报错都一样', async () => {
    const ok = script('ok.mjs', 'console.log(JSON.stringify(process.argv.slice(2))); return 7;');
    const bad = script('bad.mjs', "throw new Error('坏了');");
    const quiet = script('quiet.mjs', 'return undefined;');
    for (const env of [{}, { HTTPS_PROXY: 'http://127.0.0.1:9' }]) {
      expect(await run(ok, ['a b', '--x="1"'], env)).toEqual({ code: 7, stdout: '["a b","--x=\\"1\\""]\n' });
      expect(await run(bad, [], env)).toEqual({ code: 1, stdout: 'E:坏了\n' });
      expect(await run(quiet, [], env)).toEqual({ code: 0, stdout: '' });
    }
    expect(await run(quiet, [], { HTTPS_PROXY: 'socks5://h:1' })).toMatchObject({ code: 1, stdout: expect.stringContaining('E:不支持 socks5') });
  }, 60_000);

  it('被别的脚本 import 时不跑', async () => {
    script('lib.mjs', "console.log('跑了');");
    const main = join(dir, 'importer.mjs');
    writeFileSync(main, "import './lib.mjs';\nconsole.log('ok');\n");
    expect(await run(main, [], {})).toEqual({ code: 0, stdout: 'ok\n' });
  }, 30_000);

  // Windows 没有可投递的 SIGTERM，结束父进程就是直接结束。
  it.skipIf(process.platform === 'win32')('收到 SIGTERM 时重启出来的子进程也结束', async () => {
    const file = script('wait.mjs', "console.log(process.pid); await new Promise(() => setInterval(() => {}, 1000));");
    const parent = spawn(process.execPath, [file], { env: cleanEnv({ HTTPS_PROXY: 'http://127.0.0.1:9' }), stdio: ['ignore', 'pipe', 'inherit'] });
    const pid = Number(await new Promise((resolve) => parent.stdout.once('data', (d) => resolve(String(d)))));
    expect(pid).not.toBe(parent.pid);
    const closed = new Promise((resolve) => parent.once('close', resolve));
    parent.kill('SIGTERM');
    expect(await closed).toBe(143);
    expect(() => process.kill(pid, 0)).toThrow(/ESRCH/);
  }, 30_000);
});

describe('按类守卫', () => {
  /** 只在 GitHub 托管机上跑（没有代理环境、按稀疏检出只取单个脚本）：名字 → 调它的 workflow。 */
  const CI_ONLY = {
    'bug_feedback_sync.mjs': 'bug-feedback-sync.yml',
    'feedback_link.mjs': 'feedback-link.yml',
    'publish_official_manifest.mjs': 'publish-official-manifest.yml',
  };

  it('会发 HTTP 请求的命令行脚本，入口都是 runCli', () => {
    const files = [SCRIPTS_DIR, TOOL_DIR].flatMap((d) => readdirSync(d)
      .filter((f) => f.endsWith('.mjs') && !f.endsWith('.test.mjs') && f !== basename(ENV_PROXY)).map((f) => join(d, f)));
    const code = new Map(files.map((f) => [f, stripComments(readFileSync(f, 'utf8'))]));
    const imports = new Map(files.map((f) => [f, importsOf(f)]));
    const imported = new Set([...imports.values()].flat());
    const sends = (file, path = new Set()) => {
      if (path.has(file) || !code.has(file)) return false;
      path.add(file);
      return /(?<!["'`.\w-]|git )fetch\b(?!["'`:-])|\bglobalThis\.fetch\b/.test(code.get(file)) || imports.get(file).some((f) => sends(f, path));
    };
    const senders = files.filter((f) => (!imported.has(f) || /process\.argv\[1\]|\brunCli\(/.test(code.get(f))) && sends(f));
    const names = senders.map((f) => basename(f));
    // 守卫自己没瞎：已知会发请求的都认得出来。
    expect(names).toEqual(expect.arrayContaining(['decisions.mjs', 'sched_health.mjs', 'triggers_in_sync.mjs', 'claude_usage_upload.mjs', ...Object.keys(CI_ONLY)]));
    expect(senders.filter((f) => !/\brunCli\(import\.meta\.url,/.test(code.get(f))).map((f) => basename(f)).sort())
      .toEqual(Object.keys(CI_ONLY).sort());
  });

  it('计划任务的安装脚本带齐上传脚本 import 的模块', () => {
    const installer = readFileSync(join(TOOL_DIR, 'install_claude_usage_upload.ps1'), 'utf8');
    const need = new Set();
    const walk = (file) => {
      if (need.has(file)) return;
      need.add(file);
      importsOf(file).forEach(walk);
    };
    walk(join(TOOL_DIR, 'claude_usage_upload.mjs'));
    expect(need.size).toBeGreaterThan(1);
    for (const file of need) {
      expect(dirname(file)).toBe(TOOL_DIR);
      expect(installer).toContain(`'${basename(file)}'`);
    }
  });
});
