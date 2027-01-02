// CLI 脚本的环境代理支持：Node 自带 fetch 默认不读 HTTPS_PROXY / HTTP_PROXY / ALL_PROXY / NO_PROXY
// （除非启动时显式设 NODE_USE_ENV_PROXY=1）。本模块让脚本在默认 `node` 执行下自动遵循环境代理，
// 未设代理或命中 NO_PROXY 时保持原有直连行为不变，零外部依赖（不要求 node_modules）。
//
// 优先级与仓库既有惯例（tool/proxy_env.sh、curl、Node --use-env-proxy）一致：
//   - 小写优先于大写：https_proxy > HTTPS_PROXY、http_proxy > HTTP_PROXY、all_proxy > ALL_PROXY、no_proxy > NO_PROXY
//   - https:// 目标优先走 HTTPS_PROXY，未设时回退到 HTTP_PROXY（与 Node EnvHttpProxyAgent 一致）
//   - ALL_PROXY / all_proxy 仅在协议为 http: / https:（或省略协议的 host:port）时补全未设的 HTTP / HTTPS 代理，
//     避免本机同时设 HTTPS_PROXY=http://... 与 ALL_PROXY=socks5://... 时误覆盖或导致 Node 24 报错。
//
// 实现分层：
//   1. Node >= 24.14.0 CLI 入口调用 enableEnvProxy() → 直接使用公开内置 API http.setGlobalProxyFromEnv()
//      （底层即 Node 自带 undici EnvHttpProxyAgent，完整保留原生 fetch 语义）。
//   2. Node < 24.14.0 或作用域隔离调用 envFetch(customEnv) → 零依赖 node:http / node:https / node:tls 代理传输
//      （支持 HTTP 转发、HTTPS CONNECT 隧道、Proxy-Authorization、NO_PROXY、重定向、AbortSignal，
//       且显式传 agent: false，避免在 NODE_USE_ENV_PROXY=1 同时设置时出现双重代理）。

import http from 'node:http';
import https from 'node:https';
import net from 'node:net';
import { Readable } from 'node:stream';
import tls from 'node:tls';

const MAX_REDIRECTS = 20;
const REDIRECT_STATUSES = new Set([301, 302, 303, 307, 308]);
const NULL_BODY_STATUSES = new Set([101, 204, 205, 304]);
const ALLOWED_PROXY_PROTOCOLS = new Set(['http:', 'https:', 'socks4:', 'socks4a:', 'socks5:', 'socks5h:']);

/** @type {string | null} enableEnvProxy 当前生效的序列化配置；用于避免 envFetch 重复包装 globalThis.fetch。 */
let activeGlobalKey = null;

function firstNonEmpty(...values) {
  for (const v of values) {
    if (typeof v === 'string') {
      const trimmed = v.trim();
      if (trimmed) return trimmed;
    }
  }
  return null;
}

/** 日志 / 报错中脱敏代理地址里的 user:pass@ 凭据。 */
function redactProxyUrl(raw) {
  return String(raw).replace(/(^|\/\/)([^/@\s]+)@/, '$1***@');
}

/**
 * 规范化代理 URL：省略协议的 `host:port` 补 `http://`；非法 URL 抛出脱敏错误（不静默吞掉）。
 * @param {string | null} raw
 * @param {{httpOnly?: boolean}} [opts]
 * @returns {string | null}
 */
function normalizeProxyUrl(raw, { httpOnly = false } = {}) {
  if (!raw) return null;
  const hasScheme = /^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(raw);
  const candidate = hasScheme ? raw : `http://${raw}`;
  let parsed;
  try {
    parsed = new URL(candidate);
  } catch {
    throw new Error(`无效的代理地址：${redactProxyUrl(raw)}`);
  }
  if (!parsed.hostname) throw new Error(`无效的代理地址：${redactProxyUrl(raw)}`);
  if (httpOnly) {
    return parsed.protocol === 'http:' || parsed.protocol === 'https:' ? parsed.href : null;
  }
  if (!ALLOWED_PROXY_PROTOCOLS.has(parsed.protocol)) {
    throw new Error(`不支持的代理协议：${parsed.protocol}`);
  }
  return parsed.href;
}

/**
 * 从环境变量解析代理配置；未配置代理时返回 null。
 * @param {Record<string, string | undefined>} [env]
 * @returns {{httpProxy: string | null, httpsProxy: string | null, noProxy: string} | null}
 */
export function resolveProxyConfig(env = process.env) {
  if (!env || typeof env !== 'object') return null;
  const rawHttp = firstNonEmpty(env.http_proxy, env.HTTP_PROXY);
  const rawHttps = firstNonEmpty(env.https_proxy, env.HTTPS_PROXY);
  const rawAll = firstNonEmpty(env.all_proxy, env.ALL_PROXY);
  const noProxy = firstNonEmpty(env.no_proxy, env.NO_PROXY) ?? '';

  const allHttpProxy = normalizeProxyUrl(rawAll, { httpOnly: true });
  const httpProxy = normalizeProxyUrl(rawHttp) ?? allHttpProxy;
  const httpsProxy = normalizeProxyUrl(rawHttps) ?? allHttpProxy;

  if (!httpProxy && !httpsProxy) return null;
  return { httpProxy, httpsProxy, noProxy };
}

function defaultPortFor(protocol) {
  if (protocol === 'https:') return '443';
  if (protocol === 'http:') return '80';
  return '';
}

/**
 * 判断目标 URL 是否命中 NO_PROXY（支持 `*`、域名后缀、`.domain`、`:port`、IPv6 `[::1]` / `::1`）。
 * @param {URL | string} target
 * @param {string} noProxy
 * @returns {boolean}
 */
export function shouldBypassProxy(target, noProxy) {
  if (!noProxy) return false;
  const url = target instanceof URL ? target : new URL(String(target));
  const targetHost = url.hostname.toLowerCase().replace(/^\[|\]$/g, '');
  const targetPort = url.port || defaultPortFor(url.protocol);

  for (const rawEntry of noProxy.split(/[\s,]+/)) {
    const entry = rawEntry.trim().toLowerCase();
    if (!entry) continue;
    if (entry === '*') return true;

    let patternHost = entry;
    let patternPort = null;
    if (entry.startsWith('[')) {
      const m = /^\[([^\]]+)\](?::(\d+))?$/.exec(entry);
      if (!m) continue;
      patternHost = m[1];
      patternPort = m[2] ?? null;
    } else {
      const firstColon = entry.indexOf(':');
      const lastColon = entry.lastIndexOf(':');
      if (firstColon !== -1 && firstColon === lastColon) {
        patternHost = entry.slice(0, firstColon);
        patternPort = entry.slice(firstColon + 1) || null;
      }
    }

    if (patternPort && targetPort !== patternPort) continue;
    const domain = patternHost.startsWith('.') ? patternHost.slice(1) : patternHost;
    if (!domain) continue;
    if (targetHost === domain || targetHost.endsWith(`.${domain}`)) return true;
  }
  return false;
}

/**
 * 为指定目标 URL 选出代理 URL；未配置或命中 NO_PROXY 时返回 null。
 * @param {{httpProxy: string | null, httpsProxy: string | null, noProxy: string} | null} config
 * @param {URL | string} target
 * @returns {string | null}
 */
export function pickProxyForUrl(config, target) {
  if (!config) return null;
  const url = target instanceof URL ? target : new URL(String(target));
  if (shouldBypassProxy(url, config.noProxy)) return null;
  if (url.protocol === 'https:') return config.httpsProxy || config.httpProxy || null;
  if (url.protocol === 'http:') return config.httpProxy || null;
  return null;
}

/** @param {URL} proxyUrl */
function proxyAuthHeader(proxyUrl) {
  if (!proxyUrl.username && !proxyUrl.password) return null;
  const creds = `${decodeURIComponent(proxyUrl.username)}:${decodeURIComponent(proxyUrl.password)}`;
  return `Basic ${Buffer.from(creds, 'utf8').toString('base64')}`;
}

/** @param {unknown} body @param {Headers} headers @returns {Promise<Buffer | null>} */
async function materializeBody(body, headers) {
  if (body === undefined || body === null) return null;
  if (typeof body === 'string') return Buffer.from(body, 'utf8');
  if (Buffer.isBuffer(body)) return body;
  if (ArrayBuffer.isView(body)) return Buffer.from(body.buffer, body.byteOffset, body.byteLength);
  if (body instanceof ArrayBuffer) return Buffer.from(body);
  if (body instanceof URLSearchParams) {
    if (!headers.has('content-type')) headers.set('content-type', 'application/x-www-form-urlencoded;charset=UTF-8');
    return Buffer.from(body.toString(), 'utf8');
  }
  if (typeof Blob !== 'undefined' && body instanceof Blob) {
    if (body.type && !headers.has('content-type')) headers.set('content-type', body.type);
    return Buffer.from(await body.arrayBuffer());
  }
  if (typeof body[Symbol.asyncIterator] === 'function') {
    const chunks = [];
    for await (const chunk of body) {
      chunks.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk));
    }
    return Buffer.concat(chunks);
  }
  return Buffer.from(String(body), 'utf8');
}

/** @param {http.IncomingHttpHeaders} rawHeaders */
function toWebHeaders(rawHeaders) {
  const out = new Headers();
  for (const [k, v] of Object.entries(rawHeaders)) {
    if (v === undefined) continue;
    if (Array.isArray(v)) {
      for (const item of v) out.append(k, item);
    } else {
      out.append(k, v);
    }
  }
  return out;
}

/**
 * 经 HTTP / HTTPS 代理执行单次请求（不跟重定向），返回 Node IncomingMessage。
 * @param {URL} targetUrl
 * @param {URL} proxyUrl
 * @param {{method: string, headers: Headers, bodyBuf: Buffer | null, signal?: AbortSignal, tls?: import('node:tls').ConnectionOptions}} reqOpts
 * @returns {Promise<http.IncomingMessage>}
 */
function sendViaProxy(targetUrl, proxyUrl, reqOpts) {
  const { method, headers, bodyBuf, signal, tls: tlsOpts } = reqOpts;
  if (proxyUrl.protocol !== 'http:' && proxyUrl.protocol !== 'https:') {
    return Promise.reject(new Error(`不支持的代理协议：${proxyUrl.protocol}`));
  }
  if (signal?.aborted) {
    return Promise.reject(signal.reason ?? new DOMException('This operation was aborted', 'AbortError'));
  }

  const proxyMod = proxyUrl.protocol === 'https:' ? https : http;
  const proxyHost = proxyUrl.hostname.replace(/^\[|\]$/g, '');
  const proxyPort = Number(proxyUrl.port || defaultPortFor(proxyUrl.protocol));
  const proxyAuth = proxyAuthHeader(proxyUrl);

  const wireHeaders = {};
  headers.forEach((value, key) => {
    wireHeaders[key] = value;
  });
  wireHeaders.host = targetUrl.host;
  // 非池化单次连接：默认声明 Connection: close，避免上游 keep-alive 拖住代理隧道与 CLI 进程退出。
  if (!headers.has('connection')) wireHeaders.connection = 'close';
  if (bodyBuf !== null && !headers.has('content-length')) {
    wireHeaders['content-length'] = String(bodyBuf.byteLength);
  }

  if (targetUrl.protocol === 'http:') {
    if (proxyAuth) wireHeaders['proxy-authorization'] = proxyAuth;
    return new Promise((resolve, reject) => {
      const req = proxyMod.request({
        host: proxyHost,
        port: proxyPort,
        method,
        path: targetUrl.href,
        headers: wireHeaders,
        agent: false,
        signal,
        ...(proxyUrl.protocol === 'https:' && tlsOpts ? tlsOpts : {}),
      }, resolve);
      req.on('error', reject);
      if (bodyBuf !== null) req.write(bodyBuf);
      req.end();
    });
  }

  // https:// 目标：先向代理发 CONNECT 建立隧道，再在隧道上做 TLS 握手与 HTTPS 请求。
  const targetPort = targetUrl.port || '443';
  const bareHost = targetUrl.hostname.replace(/^\[|\]$/g, '');
  const authority = bareHost.includes(':') ? `[${bareHost}]:${targetPort}` : `${bareHost}:${targetPort}`;
  const connectHeaders = { Host: authority };
  if (proxyAuth) connectHeaders['Proxy-Authorization'] = proxyAuth;

  return new Promise((resolve, reject) => {
    let settled = false;
    const fail = (err) => {
      if (settled) return;
      settled = true;
      reject(err);
    };

    const connectReq = proxyMod.request({
      host: proxyHost,
      port: proxyPort,
      method: 'CONNECT',
      path: authority,
      headers: connectHeaders,
      agent: false,
      signal,
      ...(proxyUrl.protocol === 'https:' && tlsOpts ? tlsOpts : {}),
    });

    connectReq.on('error', fail);
    // 代理拒绝 CONNECT 但返回了普通 HTTP 响应而非切换协议时，如实报错并关闭连接。
    connectReq.on('response', (res) => {
      res.resume();
      fail(new Error(`代理 CONNECT 失败：HTTP ${res.statusCode}`));
    });
    connectReq.on('connect', (connectRes, socket, head) => {
      if (connectRes.statusCode !== 200) {
        socket.destroy();
        fail(new Error(`代理 CONNECT 失败：HTTP ${connectRes.statusCode}`));
        return;
      }
      if (head && head.length > 0) socket.unshift(head);

      const servername = net.isIP(bareHost) ? undefined : bareHost;
      // 用 http.request + createConnection（不设 agent）：ClientRequest 直接走已建好的 TLS 隧道，
      // 不经 globalAgent（避免 NODE_USE_ENV_PROXY=1 下双重代理）也不对目标域名做本地 DNS 解析。
      const req = http.request({
        method,
        path: `${targetUrl.pathname}${targetUrl.search}`,
        headers: wireHeaders,
        signal,
        createConnection: () => tls.connect({ socket, servername, ...tlsOpts }),
      }, (res) => {
        if (settled) {
          res.resume();
          socket.destroy();
          return;
        }
        settled = true;
        res.once('close', () => socket.destroy());
        resolve(res);
      });
      req.on('error', (err) => {
        socket.destroy();
        fail(err);
      });
      if (bodyBuf !== null) req.write(bodyBuf);
      req.end();
    });
    connectReq.end();
  });
}

/**
 * 判断当前 Node 内置 undici 的 ProxyAgent 是否对纯 http:// 目标使用 RFC 9112 绝对 URI 转发（而非 CONNECT 隧道）。
 * undici < 8.7.0（含 Node 24 LTS 内置的 undici 7.x）默认对 http:// 也发 CONNECT（见 undici#5093），
 * 在标准正向代理（仅允许 443 端口 CONNECT 或在 HTTP 转发请求上改写凭据头）下会失败；
 * undici >= 8.7.0（Node 26+）引入 Http1ProxyWrapper 后默认对 http:// 走绝对 URI 转发。
 * @param {string | undefined} [undiciVersion]
 * @returns {boolean}
 */
export function supportsNativeHttpForwardProxy(undiciVersion = process.versions.undici) {
  if (typeof undiciVersion !== 'string') return false;
  const m = /^(\d+)\.(\d+)\.(\d+)/.exec(undiciVersion.trim());
  if (!m) return false;
  const major = Number(m[1]);
  const minor = Number(m[2]);
  return major > 8 || (major === 8 && minor >= 7);
}

/**
 * 构造作用域隔离的代理感知 fetch（供 Node < 24.14 回退、undici < 8.7 的纯 HTTP 转发垫片与自定义 env 注入使用）。
 * 命中 NO_PROXY 或目标协议未配代理时直接委托给 baseFetch，行为不变。
 * @param {{httpProxy: string | null, httpsProxy: string | null, noProxy: string} | null} config
 * @param {typeof fetch} [baseFetch]
 * @param {{tls?: import('node:tls').ConnectionOptions, httpOnly?: boolean}} [opts]
 * @returns {typeof fetch}
 */
export function createProxyFetch(config, baseFetch = globalThis.fetch, opts = {}) {
  if (!config) return baseFetch;

  return async function proxyFetch(input, init = {}) {
    const fromReq = typeof Request !== 'undefined' && input instanceof Request;
    let currentUrl = new URL(fromReq ? input.url : input instanceof URL ? input.href : String(input));
    let method = (init.method ?? (fromReq ? input.method : 'GET')).toUpperCase();
    const headers = new Headers(fromReq ? input.headers : undefined);
    if (init.headers) new Headers(init.headers).forEach((v, k) => headers.set(k, v));
    const signal = init.signal ?? (fromReq ? input.signal : undefined);
    const redirect = init.redirect ?? (fromReq ? input.redirect : 'follow');
    const rawBody = init.body !== undefined ? init.body : (fromReq && input.body ? Buffer.from(await input.arrayBuffer()) : undefined);
    let bodyBuf = await materializeBody(rawBody, headers);

    for (let hops = 0; ; hops += 1) {
      const proxyHref = (opts.httpOnly && currentUrl.protocol !== 'http:')
        ? null
        : pickProxyForUrl(config, currentUrl);
      if (!proxyHref) {
        if (hops === 0) return baseFetch(input, init);
        return baseFetch(currentUrl, { method, headers, body: bodyBuf ?? undefined, signal, redirect });
      }

      const res = await sendViaProxy(currentUrl, new URL(proxyHref), {
        method, headers, bodyBuf, signal, tls: opts.tls,
      });
      const status = res.statusCode ?? 500;
      const resHeaders = toWebHeaders(res.headers);
      const location = resHeaders.get('location');

      if (REDIRECT_STATUSES.has(status) && location) {
        if (redirect === 'manual') {
          res.resume();
          return new Response(null, { status, statusText: res.statusMessage || '', headers: resHeaders });
        }
        if (redirect === 'error') {
          res.resume();
          throw new TypeError(`Redirect not allowed: ${status}`);
        }
        if (hops >= MAX_REDIRECTS) {
          res.resume();
          throw new TypeError('Too many redirects');
        }
        res.resume();
        const nextUrl = new URL(location, currentUrl);
        if (nextUrl.origin !== currentUrl.origin) headers.delete('authorization');
        if (status === 303 || ((status === 301 || status === 302) && method === 'POST')) {
          method = 'GET';
          bodyBuf = null;
          headers.delete('content-type');
          headers.delete('content-length');
        }
        currentUrl = nextUrl;
        continue;
      }

      if (method === 'HEAD' || NULL_BODY_STATUSES.has(status)) {
        res.resume();
        return new Response(null, { status, statusText: res.statusMessage || '', headers: resHeaders });
      }
      return new Response(Readable.toWeb(res), { status, statusText: res.statusMessage || '', headers: resHeaders });
    }
  };
}

/** @param {{httpProxy: string | null, httpsProxy: string | null, noProxy: string}} config */
function toNodeProxyEnv(config) {
  /** @type {Record<string, string>} */
  // 始终显式传 NO_PROXY（含空串），避免 EnvHttpProxyAgent 在未传时回落读取宿主 process.env.NO_PROXY。
  const out = { NO_PROXY: config.noProxy };
  if (config.httpProxy) out.HTTP_PROXY = config.httpProxy;
  if (config.httpsProxy) out.HTTPS_PROXY = config.httpsProxy;
  return out;
}

/**
 * 为当前进程启用环境代理（CLI 入口调用）。未设代理时为空操作。
 * Node >= 24.14 优先走内置 http.setGlobalProxyFromEnv；其中 undici < 8.7.0（如 Node 24 LTS 的 undici 7.x）
 * 对纯 http:// 请求仍走 CONNECT 隧道，因此额外对 http:// 套一层 RFC 9112 正向代理垫片，https:// 继续走原生路径；
 * Node < 24.14 自动回退到完整 createProxyFetch。返回幂等的 restore() 以便测试还原。
 * @param {Record<string, string | undefined>} [env]
 * @param {{preferNative?: boolean, undiciVersion?: string}} [opts]
 * @returns {() => void}
 */
export function enableEnvProxy(env = process.env, { preferNative = true, undiciVersion = process.versions.undici } = {}) {
  const config = resolveProxyConfig(env);
  if (!config) return () => {};

  const key = JSON.stringify(config);
  const prevKey = activeGlobalKey;
  let restored = false;

  if (preferNative && typeof http.setGlobalProxyFromEnv === 'function') {
    const restoreNative = http.setGlobalProxyFromEnv(toNodeProxyEnv(config));
    const needHttpForwardShim = Boolean(config.httpProxy) && !supportsNativeHttpForwardProxy(undiciVersion);
    const prevFetch = needHttpForwardShim ? globalThis.fetch : null;
    if (needHttpForwardShim) {
      globalThis.fetch = createProxyFetch(config, prevFetch, { httpOnly: true });
    }
    activeGlobalKey = key;
    return function restore() {
      if (restored) return;
      restored = true;
      if (needHttpForwardShim) globalThis.fetch = prevFetch;
      restoreNative();
      activeGlobalKey = prevKey;
    };
  }

  const prevFetch = globalThis.fetch;
  globalThis.fetch = createProxyFetch(config, prevFetch);
  activeGlobalKey = key;
  return function restore() {
    if (restored) return;
    restored = true;
    globalThis.fetch = prevFetch;
    activeGlobalKey = prevKey;
  };
}

/**
 * 返回遵循指定 env 代理配置的 fetch：
 * - 未设代理 → 原样返回 baseFetch；
 * - 已由 enableEnvProxy 对同一配置全局启用且 baseFetch 是 globalThis.fetch → 直接返回 globalThis.fetch；
 * - 否则返回隔离的 createProxyFetch（不污染全局状态）。
 * @param {Record<string, string | undefined>} [env]
 * @param {typeof fetch} [baseFetch]
 * @returns {typeof fetch}
 */
export function envFetch(env = process.env, baseFetch = globalThis.fetch) {
  const config = resolveProxyConfig(env);
  if (!config) return baseFetch;
  if (baseFetch === globalThis.fetch && activeGlobalKey === JSON.stringify(config)) {
    return globalThis.fetch;
  }
  return createProxyFetch(config, baseFetch);
}

/**
 * 给 wrangler 子进程补全代理环境：wrangler 自己认 HTTPS_PROXY / HTTP_PROXY，但默认不读 ALL_PROXY、
 * 也不补全省略协议的 host:port。未设代理或无需补全时原样返回 env。
 * @param {Record<string, string | undefined>} [env]
 * @returns {Record<string, string | undefined>}
 */
export function wranglerProxyEnv(env = process.env) {
  const config = resolveProxyConfig(env);
  if (!config) return env;
  const rawHttps = firstNonEmpty(env.https_proxy, env.HTTPS_PROXY);
  const rawHttp = firstNonEmpty(env.http_proxy, env.HTTP_PROXY);
  const needHttps = Boolean(config.httpsProxy && !rawHttps);
  const needHttp = Boolean(config.httpProxy && !rawHttp);
  const normalizedHttps = Boolean(rawHttps && !/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(rawHttps));
  const normalizedHttp = Boolean(rawHttp && !/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//.test(rawHttp));
  if (!needHttps && !needHttp && !normalizedHttps && !normalizedHttp) return env;
  const next = { ...env };
  if (config.httpsProxy && (needHttps || normalizedHttps)) {
    next.HTTPS_PROXY = config.httpsProxy;
    if (firstNonEmpty(env.https_proxy)) next.https_proxy = config.httpsProxy;
  }
  if (config.httpProxy && (needHttp || normalizedHttp)) {
    next.HTTP_PROXY = config.httpProxy;
    if (firstNonEmpty(env.http_proxy)) next.http_proxy = config.httpProxy;
  }
  return next;
}
