// Fushi 地址的唯一解析口（纯函数，SW / 设置页 / node 测试共用）：把「Host 栏 + Port 栏 + 自动配置」
// 变成请求用的 base。
//
// Host 栏收两种写法：
//   · 裸主机：`127.0.0.1` / `nas` / `::1` / `nas:38765`——协议 http，没写端口时用自动配置的端口（老行为）；
//   · 完整地址：`http://192.168.1.5:38765` / `https://fushi.example.com`——没写端口时按协议取 80 / 443，
//     不套自动配置的端口（那是本机 Fushi app 的端口，与这个地址无关）。
// Port 栏填了就以它为准。带用户名密码、路径、其它协议的一律拒绝并给出错误码（设置页显示给用户），
// 不拼出一个打不通的地址。
(function (root, factory) {
  var api = factory();
  if (typeof module !== 'undefined' && module.exports) module.exports = api;
  if (root) root.FUSHI_ADDRESS = api;
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';

  var errors = Object.freeze({
    scheme: 'scheme',       // http / https 以外的协议
    userinfo: 'userinfo',   // user:password@
    path: 'path',           // 主机和端口后面还有路径 / 查询 / 锚点
    port: 'port',           // 端口不是 1–65535 的整数
    invalid: 'invalid',     // 不是合法的主机名 / IP
  });

  function schemeDefaultPort(scheme) { return scheme === 'https' ? 443 : 80; }

  function validPort(value) {
    return Number.isInteger(value) && value >= 1 && value <= 65535;
  }

  // authority（`主机`、`主机:端口`、`[IPv6]`、`[IPv6]:端口`、裸 IPv6）→ {host, port}；port null = 没写。
  // 冒号不止一个又没有方括号的是裸 IPv6：无从区分末段是不是端口，整串当地址。
  function splitAuthority(authority) {
    var m = /^(\[[^\]]*\])(?::(.*))?$/.exec(authority);
    if (m) return { host: m[1], port: m[2] ? m[2] : null };
    var colons = authority.split(':').length - 1;
    if (colons > 1) return { host: '[' + authority + ']', port: null };
    if (colons === 1) {
      var at = authority.indexOf(':');
      return { host: authority.slice(0, at), port: authority.slice(at + 1) || null };
    }
    return { host: authority, port: null };
  }

  // Host 栏文本 → {ok:true, scheme, full, host, port} | {ok:false, error}。full = 写了协议。
  function parseHost(text) {
    var rest = text;
    var scheme = 'http';
    var full = false;
    var m = /^([a-z][a-z0-9+.-]*):\/\//i.exec(text);
    if (m) {
      scheme = m[1].toLowerCase();
      if (scheme !== 'http' && scheme !== 'https') return { ok: false, error: errors.scheme };
      full = true;
      rest = text.slice(m[0].length);
    }
    var end = rest.search(/[\/\\?#]/);
    var authority = end < 0 ? rest : rest.slice(0, end);
    if (authority.indexOf('@') >= 0) return { ok: false, error: errors.userinfo };
    // 只有结尾的斜杠不算路径（浏览器地址栏复制出来就带一个）。
    if (end >= 0 && !/^\/+$/.test(rest.slice(end))) return { ok: false, error: errors.path };
    var parts = splitAuthority(authority);
    var port = null;
    if (parts.port !== null) {
      port = /^\d+$/.test(parts.port) ? Number(parts.port) : NaN;
      if (!validPort(port)) return { ok: false, error: errors.port };
    }
    if (!parts.host || /\s/.test(parts.host)) return { ok: false, error: errors.invalid };
    try {
      if (!new URL(scheme + '://' + parts.host).hostname) return { ok: false, error: errors.invalid };
    } catch (_) {
      return { ok: false, error: errors.invalid };
    }
    return { ok: true, scheme: scheme, full: full, host: parts.host, port: port };
  }

  // 自动配置写的是不是这台机器：主机名相同，或两边都是本机回环（127.0.0.1 与 localhost 混写）。
  function sameMachine(a, b) {
    function name(parsed) { return new URL(parsed.scheme + '://' + parsed.host).hostname; }
    function loopback(host) { return host === 'localhost' || host === '[::1]' || /^127\.\d+\.\d+\.\d+$/.test(host); }
    if (!b.ok) return false;
    return name(a) === name(b) || (loopback(name(a)) && loopback(name(b)));
  }

  /**
   * @param {{host?: string, port?: number|string, defaultHost: string, defaultPort: number}} input
   *   host / port 是用户填的（空 = 没填），default* 是自动配置。
   * @returns {{ok: true, base: string, scheme: 'http'|'https', port: number, hostPort: number|null,
   *   ownsPort: boolean, autoHost: boolean} | {ok: false, error: string}}
   *   hostPort = Host 栏自己定下的端口：写明的，或完整地址按协议的缺省（与浏览器同义）；null = 裸主机没写。
   *   ownsPort = 用的就是 hostPort（Port 栏没填）。
   *   autoHost = 连的就是自动配置那台机器。自动配置的密钥只能发给它：别的机器拿到就能调本机的 Fushi。
   */
  function resolve(input) {
    var o = input || {};
    var typed = String(o.host == null ? '' : o.host).trim();
    var auto = parseHost(String(o.defaultHost || '').trim());
    var parsed = typed ? parseHost(typed) : auto;
    if (!parsed.ok) return parsed;
    var field = null;
    var rawField = String(o.port == null ? '' : o.port).trim();
    if (rawField !== '' && rawField !== '0') {
      field = Number(rawField);
      if (!validPort(field)) return { ok: false, error: errors.port };
    }
    var hostPort = parsed.port !== null ? parsed.port : (parsed.full ? schemeDefaultPort(parsed.scheme) : null);
    var port;
    if (field !== null) port = field;
    else port = hostPort !== null ? hostPort : Number(o.defaultPort);
    // 完整地址的缺省端口不写进 base（与浏览器、用户看到的地址一致）；裸主机照旧恒带端口。
    var suffix = parsed.full && port === schemeDefaultPort(parsed.scheme) ? '' : ':' + port;
    return {
      ok: true,
      base: parsed.scheme + '://' + parsed.host + suffix,
      scheme: parsed.scheme,
      port: port,
      hostPort: hostPort,
      ownsPort: field === null && hostPort !== null,
      autoHost: !typed || sameMachine(parsed, auto),
    };
  }

  /**
   * base 实际连的端口。URL.port 在 80 / 443 时是空串，直接读它会错报成别的端口。
   * @param {string} base
   * @returns {number|null}
   */
  function portOf(base) {
    try {
      var url = new URL(base);
      return url.port ? Number(url.port) : schemeDefaultPort(url.protocol.replace(':', ''));
    } catch (_) {
      return null;
    }
  }

  return { errors: errors, resolve: resolve, portOf: portOf };
});
