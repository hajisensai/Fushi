/// WebUI / admin API 的 HTTP 服务：独立端口、admin token 鉴权、静态单页。
///
/// 鉴权两条路：
/// - `Authorization: Bearer <admin_token>`（脚本 / curl）
/// - cookie `fushi_admin=<随机会话值>`（浏览器；`POST /login` 用表单交 token 换到，见
///   [AdminSessions]）
///
/// 不做用户系统：单管理员、局域网。跨站请求靠 cookie `SameSite=Strict` 挡，同主机其他端口 /
/// 同域其他子域的页面靠来源判据挡（[adminCookieRequestAllowed]）。TLS 与互联端口共用同一份自签证书（`tls: true` 时）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_sessions.dart';
import 'package:fushi_server/src/admin/web_kit.dart';
import 'package:fushi_server/src/admin/web_ui.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart' show CtlCallOrigin;
import 'package:shelf/shelf.dart' as shelf;
import 'package:shelf/shelf_io.dart' as shelf_io;

class AdminServer {
  /// [api]：与远端 AI 助手共用的那一份 admin API（`serve` 里建一份，两边状态一致，
  /// 例如模型下载中的去重）；不给就自建。
  AdminServer({
    required this.ctx,
    required this.token,
    this.securityContext,
    AdminApi? api,
  }) : _api = api ?? AdminApi(ctx);

  final AdminContext ctx;
  final String token;
  final SecurityContext? securityContext;
  final AdminApi _api;
  late final AdminSessions _sessions = AdminSessions(
    file: File(ctx.paths.area(ServerStorageArea.adminSessions).path),
    token: token,
    onSaveError: (Object e) => ctx.log.log(
      'AdminSessions',
      tr(
        '登录会话没能存盘，重启后可能要重新登录: $e',
        'Could not save sign-in sessions; signing in again may be needed after a restart: $e',
      ),
    ),
  );
  HttpServer? _server;

  int? get port => _server?.port;

  Future<void> start() async {
    await _sessions.load();
    final shelf.Handler handler = const shelf.Pipeline()
        .addMiddleware(_noCache)
        .addHandler(_dispatch);
    final Object address = ctx.config.adminBind == '0.0.0.0'
        ? InternetAddress.anyIPv4
        : ctx.config.adminBind;
    _server = await shelf_io.serve(
      handler,
      address,
      ctx.config.adminPort,
      securityContext: securityContext,
    );
    _server!.autoCompress = true;
  }

  Future<void> stop() async {
    final HttpServer? s = _server;
    _server = null;
    await s?.close(force: true);
    await _sessions.dispose();
  }

  static shelf.Handler _noCache(shelf.Handler inner) =>
      (shelf.Request request) async {
        final shelf.Response response = await inner(request);
        return response.change(
          headers: <String, String>{
            // /kit/ 的版本化静态资源自带长缓存，其余一律不缓存。
            'Cache-Control': response.headers['cache-control'] ?? 'no-store',
            'X-Content-Type-Options': 'nosniff',
            'X-Frame-Options': 'DENY',
          },
        );
      };

  bool _bearer(shelf.Request request) =>
      adminBearerAuthorized(request.headers['authorization'], token);

  bool _session(shelf.Request request) =>
      adminCookieValues(request.headers['cookie']).any(_sessions.accepts);

  static shelf.Response _refused(int status, Map<String, Object?> body) =>
      shelf.Response(
        status,
        body: jsonEncode(body),
        headers: const <String, String>{
          'Content-Type': 'application/json; charset=utf-8',
        },
      );

  static shelf.Response _foreignOrigin() => _refused(403, <String, Object?>{
    'error': tr(
      '拒绝来自其他网页的请求：只有 WebUI 自己的页面能用登录会话，脚本请用 Authorization: Bearer',
      'Rejected a request from another web page: only the WebUI itself may use the sign-in session; scripts should send Authorization: Bearer',
    ),
    'reason': 'cross_origin',
  });

  static const String _clearCookie =
      'fushi_admin=; Path=/; Max-Age=0; HttpOnly; SameSite=Strict';

  Future<shelf.Response> _dispatch(shelf.Request request) async {
    final String path = '/${request.url.path}';
    final String method = request.method.toUpperCase();

    if (method == 'POST' && path == '/login') return _login(request);
    if (method == 'POST' && path == '/logout') return _logout(request);

    if (path.startsWith('/api/admin/')) {
      // 拿口令来的是命令行、脚本、外部 AI；WebUI 只用登录会话（见 server_ai_route.dart）。
      if (_bearer(request)) {
        return _api.handle(request, origin: CtlCallOrigin.cli);
      }
      if (!_session(request)) {
        return _refused(401, const <String, Object?>{'error': 'unauthorized'});
      }
      if (!adminCookieRequestAllowed(request.headers)) return _foreignOrigin();
      return _api.handle(request, origin: CtlCallOrigin.app);
    }

    if (method == 'GET' && path.startsWith('/kit/')) {
      return serveWebKitFile(path.substring('/kit/'.length));
    }

    if (method == 'GET' && (path == '/' || path == '/index.html')) {
      final bool signedIn = _bearer(request) || _session(request);
      // 旧版发的 cookie 值就是 admin_token：已经不认，当场清掉，别再让它发给同主机的其他服务。
      // 只清这一种——认不出的可能是同一台主机上另一个 fushi_server 的会话。
      final bool legacyCookie = adminCookieValues(
        request.headers['cookie'],
      ).any((String v) => adminConstantTimeEquals(v, token));
      return shelf.Response.ok(
        signedIn
            ? renderAdminWebUi(ctx.config.language)
            : renderAdminLogin(ctx.config.language),
        headers: <String, String>{
          'Content-Type': 'text/html; charset=utf-8',
          if (legacyCookie) 'Set-Cookie': _clearCookie,
        },
      );
    }
    return shelf.Response.notFound('not found');
  }

  /// 会话在服务端作废，不只是让浏览器忘掉：别处留着的 cookie 也不能再用。
  Future<shelf.Response> _logout(shelf.Request request) async {
    if (_session(request) && !adminCookieRequestAllowed(request.headers)) {
      return _foreignOrigin();
    }
    for (final String value in adminCookieValues(request.headers['cookie'])) {
      await _sessions.close(value);
    }
    return shelf.Response.found(
      '/',
      headers: const <String, String>{'Set-Cookie': _clearCookie},
    );
  }

  Future<shelf.Response> _login(shelf.Request request) async {
    final String body = await request.readAsString();
    final Map<String, String> form = Uri.splitQueryString(body);
    final String supplied = (form['token'] ?? '').trim();
    if (!adminConstantTimeEquals(supplied, token)) {
      // 失败故意慢一拍：单管理员 token 没有锁定策略，靠这一点抬高暴力成本。
      await Future<void>.delayed(const Duration(milliseconds: 800));
      return shelf.Response.ok(
        renderAdminLogin(ctx.config.language, tokenError: true),
        headers: const <String, String>{
          'Content-Type': 'text/html; charset=utf-8',
        },
      );
    }
    return shelf.Response.found(
      '/',
      headers: <String, String>{
        'Set-Cookie': adminSetCookieValue(
          await _sessions.open(),
          secure: securityContext != null,
        ),
      },
    );
  }
}

/// `Authorization: Bearer <admin_token>`（CLI / 脚本）。
bool adminBearerAuthorized(String? authorization, String token) =>
    authorization != null &&
    authorization.startsWith('Bearer ') &&
    adminConstantTimeEquals(authorization.substring(7).trim(), token);

/// `Cookie` 头里全部 `fushi_admin` 的值（同名 cookie 可能不止一个）。
///
/// **cookie 值是编码过的**：会话值是 `base64Url.encode(32 字节)`，必然以 `=` 结尾，而
/// `=` 在 cookie value 里按 RFC 6265 必须编码，所以写侧（[adminSetCookieValue]）走
/// `Uri.encodeComponent`，读侧必须解回来，否则「登录说成功、下一跳又被弹回登录」。
/// 解码失败（畸形的 % 序列）的丢掉，**不回退成原串**。
Iterable<String> adminCookieValues(String? cookie) sync* {
  if (cookie == null) return;
  for (final String part in cookie.split(';')) {
    final String kv = part.trim();
    if (!kv.startsWith('fushi_admin=')) continue;
    try {
      yield Uri.decodeComponent(kv.substring('fushi_admin='.length));
    } on ArgumentError {
      continue;
    } on FormatException {
      continue;
    }
  }
}

/// WebUI 自己的请求都带的头。跨源页面加不上它：自定义头要先过预检，而这里从不应答预检。
const String kAdminWebUiHeader = 'x-fushi-admin';

/// 靠 cookie 鉴权的请求是不是 WebUI 自己发的（BUG-6855）。`SameSite=Strict` 不分端口和子域，
/// 同一台主机其他端口、同域其他子域上的页面发来的请求照样带着 cookie。
///
/// 判据沿用 BUG-6160（`fushi_api_cors.dart`）：浏览器标明来自别处的拒绝，来源头一个都没有的
/// 放行（非浏览器客户端、不发这些头的老浏览器）。那边按白名单放行本机页面与扩展，这里只认
/// 同源——「本机其他端口的页面」正是要挡的。
///
/// - `Sec-Fetch-Site`（HTTPS 与 localhost 上才有）是浏览器自己的结论，与反代怎么改 `Host`
///   无关，有它就听它的；`none` = 用户直接打开。
/// - 没有它（明文 HTTP、老浏览器）：带 [kAdminWebUiHeader] 的是 WebUI 自己；否则 `Origin`
///   要与 `Host` 是同一个主机和端口。前者让改写了 `Host` 的反代不用任何配置也能用。
///
/// 不分方法：带来源的跨源 GET 也没有正当用途（`/api/admin/host/*` 会转进互联接口）。
bool adminCookieRequestAllowed(Map<String, String> headers) {
  final String? site = headers['sec-fetch-site']?.trim().toLowerCase();
  if (site != null) return site == 'same-origin' || site == 'none';
  if (headers.containsKey(kAdminWebUiHeader)) return true;
  final String? origin = headers['origin'];
  if (origin == null) return true;
  final Uri? from = Uri.tryParse(origin);
  if (from == null || from.host.isEmpty) return false;
  final Uri? self = Uri.tryParse('${from.scheme}://${headers['host'] ?? ''}');
  return self != null && self.host == from.host && self.port == from.port;
}

/// 常数时间字符串比较（长度不同直接 false —— 长度本就不是秘密）。
bool adminConstantTimeEquals(String a, String b) {
  if (a.length != b.length) return false;
  int diff = 0;
  for (int i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

/// 登录成功时下发的 Set-Cookie 值（纯函数：与 [adminCookieValues] 成对，
/// 「写什么就必须读得回什么」由测试钉死）。
String adminSetCookieValue(String session, {required bool secure}) =>
    'fushi_admin=${Uri.encodeComponent(session)}; Path=/; HttpOnly; SameSite=Strict'
    '${secure ? '; Secure' : ''}; Max-Age=${AdminSessions.lifetime.inSeconds}';
