import 'package:shelf/shelf.dart' as shelf;

import 'package:fushi_engine/srs/ankiconnect/srs_ankiconnect_endpoint.dart'
    show kSrsAnkiDefaultCorsOrigins, srsAnkiOriginAllowed;

/// 网页（非扩展）跨源调 Fushi API 时浏览器能读到的响应头：查词耗时 / 缓存 / trace id
/// （`/api/lookup/dictionary`）与按配置处理的生效 / 缺失配置号（`x-fushi-profile-*`）。
const String kFushiApiCorsExposeHeaders =
    'Server-Timing, X-Fushi-Lookup-Cache, X-Fushi-Lookup-Id, '
    'x-fushi-profile-active, x-fushi-profile-missing';

/// 预检没带 `Access-Control-Request-Headers` 时声明的允许头。`Authorization` 必须
/// 逐字列出：规范里 `Access-Control-Allow-Headers: *` 不覆盖它。
const String _kDefaultAllowHeaders =
    'Authorization, Content-Type, X-Api-Key, X-Fushi-Profile-Id';

/// 预检被拒时的说明（浏览器控制台里只看得到状态码，这句给直接 curl / 看网络面板的人）。
const String kFushiApiCorsDeniedMessage =
    'Fushi API only accepts web pages from this device (localhost) or browser '
    'extensions until an API key is set';

/// 跨源网页 [origin] 能否读 Fushi API 的响应。
///
/// - 设了 API 密钥：任何 origin 都放行——页面必须带对密钥才过得了鉴权，CORS 不再是防线。
/// - 没设密钥：只放行本机页面（`http://localhost[:端口]` / `http://127.0.0.1[:端口]`）
///   与浏览器扩展 origin，与 AnkiConnect 兼容端点同一判据（[srsAnkiOriginAllowed]）。
///   否则任意网站都能经用户本机浏览器免密读查词结果、制卡。`null`（file:// 或沙箱
///   iframe）不放行：任何网站都能用沙箱 iframe 伪造出 `Origin: null`。
bool fushiApiCorsOriginAllowed(String origin, {required bool keyConfigured}) {
  if (keyConfigured) return true;
  return srsAnkiOriginAllowed(origin, kSrsAnkiDefaultCorsOrigins);
}

/// 外部网站的写请求被拒时的说明（发起页面读不到它，给看网络面板 / 抓包的人）。
const String kFushiApiWriteDeniedMessage =
    'Fushi API rejects write requests from other websites until an API key is '
    'set; only pages on this device (localhost) and browser extensions may '
    'send them';

/// [method] 是否是「可能有副作用」的方法。Fushi API 的业务端点全是 POST（查词也是），
/// GET / HEAD 只有静态页与按不可猜 id / token 取字节的只读端点；OPTIONS 是预检。
bool fushiApiIsWriteMethod(String method) {
  final String m = method.toUpperCase();
  return m != 'GET' && m != 'HEAD' && m != 'OPTIONS';
}

/// 写请求（[fushiApiIsWriteMethod]）该不该进 handler：挡的是「外部网站经用户本机浏览器
/// 盲发写请求」（BUG-6160）。CORS 只决定页面读不读得到响应；`text/plain` 之类的「简单
/// 请求」不经预检，请求体照样会被执行，所以写请求要在这里按来源拒绝。
///
/// - 设了 API 密钥：不在这里判——外部页面拿不到密钥，过不了鉴权。
/// - 带 `Origin`（浏览器对所有跨源写请求都带，页面脚本改不了）：与 CORS 同一份判据
///   [fushiApiCorsOriginAllowed]，只放行本机页面与浏览器扩展。`Origin: null`（沙箱
///   iframe / file://）与「域名被重绑到 127.0.0.1 的外部页面」（Origin 是那个域名）都在
///   拒绝之列。扩展 origin 放行时不再看 `Sec-Fetch-Site`（Firefox 给扩展请求标
///   `cross-site`）。
/// - 没带 `Origin`：看 [secFetchSite]。`cross-site` / `same-site` 是浏览器在替别的站点
///   发请求 → 拒绝；`same-origin` / `none`（用户直接发起、带主机权限的扩展）放行。
/// - 两个头都没有：不是浏览器（curl、mpv 脚本、yomitan-api 兼容客户端等本机进程）→ 放行；
///   它们能到这里已经过了网络访问判定（没设密钥时只有本机）。
///
/// 刻意不看 `Content-Type`：外部页面发 `application/json` 会先被预检挡掉，发
/// `text/plain` / 表单的简单请求一定带 `Origin`，已由上面拒绝；反过来要求
/// `application/json` 只会误伤不带 / 乱带 Content-Type 的本机客户端。
bool fushiApiWriteRequestAllowed({
  required String? origin,
  required String? secFetchSite,
  required bool keyConfigured,
}) {
  if (keyConfigured) return true;
  if (origin != null) {
    return fushiApiCorsOriginAllowed(origin, keyConfigured: false);
  }
  final String? site = secFetchSite?.trim().toLowerCase();
  return site != 'cross-site' && site != 'same-site';
}

/// Fushi API 的浏览器来源层（CORS + 写请求来源门）：放在网络访问判定之后、鉴权之前。
///
/// - 带 `Origin` 的 OPTIONS 预检在这里直接应答（不进鉴权：预检按规范不带
///   `Authorization`，交给鉴权只会回 401 让浏览器判跨源失败）。
/// - 写请求先过 [fushiApiWriteRequestAllowed]，没过回 403、不进 handler。
/// - 其它请求照常处理，origin 放行时给响应（含 401 / 405 等错误）补
///   `Access-Control-Allow-Origin`，页面才读得到结果与错误。
/// - [skip] 为 true 的请求（自带 Origin 白名单的 AnkiConnect 兼容端点）原样透传。
shelf.Middleware fushiApiBrowserOriginMiddleware({
  required bool Function() keyConfigured,
  required bool Function(shelf.Request request) skip,
}) {
  return (shelf.Handler inner) {
    return (shelf.Request request) async {
      if (skip(request)) return inner(request);
      final bool hasKey = keyConfigured();
      final String? origin = request.headers['origin'];
      if (fushiApiIsWriteMethod(request.method) &&
          !fushiApiWriteRequestAllowed(
            origin: origin,
            secFetchSite: request.headers['sec-fetch-site'],
            keyConfigured: hasKey,
          )) {
        return shelf.Response.forbidden(
          kFushiApiWriteDeniedMessage,
          headers: const <String, String>{'Vary': 'Origin'},
        );
      }
      if (origin == null) return inner(request);
      final bool allowed = fushiApiCorsOriginAllowed(
        origin,
        keyConfigured: hasKey,
      );
      final bool preflight =
          request.method.toUpperCase() == 'OPTIONS' &&
          request.headers.containsKey('access-control-request-method');
      if (preflight) {
        if (!allowed) {
          return shelf.Response.forbidden(
            kFushiApiCorsDeniedMessage,
            headers: const <String, String>{'Vary': 'Origin'},
          );
        }
        final String? requestedHeaders =
            request.headers['access-control-request-headers'];
        return shelf.Response(
          204,
          headers: <String, String>{
            'Access-Control-Allow-Origin': origin,
            'Access-Control-Allow-Methods': 'GET, HEAD, POST, OPTIONS',
            'Access-Control-Allow-Headers':
                requestedHeaders == null || requestedHeaders.trim().isEmpty
                ? _kDefaultAllowHeaders
                : requestedHeaders,
            'Access-Control-Max-Age': '600',
            // Chrome 私有网络访问：公网页面打本机 / 局域网地址的预检带这个头，要明确同意。
            if (request.headers['access-control-request-private-network'] ==
                'true')
              'Access-Control-Allow-Private-Network': 'true',
            'Vary': 'Origin',
          },
        );
      }
      final shelf.Response response = await inner(request);
      if (!allowed) return response;
      return response.change(
        headers: <String, String>{
          'Access-Control-Allow-Origin': origin,
          'Access-Control-Expose-Headers': kFushiApiCorsExposeHeaders,
          'Vary': 'Origin',
        },
      );
    };
  };
}
