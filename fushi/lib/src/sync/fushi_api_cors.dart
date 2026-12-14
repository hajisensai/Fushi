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

/// Fushi API 的 CORS 层：放在网络访问判定之后、鉴权之前。
///
/// - 带 `Origin` 的 OPTIONS 预检在这里直接应答（不进鉴权：预检按规范不带
///   `Authorization`，交给鉴权只会回 401 让浏览器判跨源失败）。
/// - 其它请求照常处理，origin 放行时给响应（含 401 / 405 等错误）补
///   `Access-Control-Allow-Origin`，页面才读得到结果与错误。
/// - [skip] 为 true 的请求（自带 CORS 的 AnkiConnect 兼容端点）原样透传。
shelf.Middleware fushiApiCorsMiddleware({
  required bool Function() keyConfigured,
  required bool Function(shelf.Request request) skip,
}) {
  return (shelf.Handler inner) {
    return (shelf.Request request) async {
      final String? origin = request.headers['origin'];
      if (origin == null || skip(request)) return inner(request);
      final bool allowed = fushiApiCorsOriginAllowed(
        origin,
        keyConfigured: keyConfigured(),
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
