import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_server/src/admin/admin_wire.dart';
import 'package:shelf/shelf.dart' as shelf;

/// 测试用：把一个「说 HTTP 的假 admin」（或一个想看见每次调用的拦截器）接成
/// [AdminInvoke]。
///
/// 生产里服务端操作按端点声明进程内直接调 admin 路由表（`AdminApi.invoke`），没有
/// 这一层；测试里的假 admin 是手写的 `switch ((method, path))`，拦截器要按
/// `METHOD /path` 记调用——这里把一次调用拼成它们认得的请求：POST / PUT / PATCH 的
/// 参数进 JSON body，其余进 query；>= 400 抛 [CtlFailure]（短码按状态码，消息取错误
/// 体的 `error`），与 `AdminRouteTable.invoke` 同一个口径。
AdminInvoke shelfAdminInvoke(
  Future<shelf.Response> Function(shelf.Request request) dispatch,
) =>
    (
      OpSpec endpoint, {
      Map<String, String> pathArgs = const <String, String>{},
      Map<String, Object?> body = const <String, Object?>{},
    }) async {
      final String method = endpoint.method;
      final bool hasBody =
          method == 'POST' || method == 'PUT' || method == 'PATCH';
      Uri uri = Uri.parse('http://localhost${endpoint.fillPath(pathArgs)}');
      if (!hasBody && body.isNotEmpty) {
        uri = uri.replace(
          queryParameters: <String, String>{
            for (final MapEntry<String, Object?> e in body.entries)
              if (e.value != null) e.key: '${e.value}',
          },
        );
      }
      final shelf.Response response = await dispatch(
        shelf.Request(
          method,
          uri,
          body: hasBody ? jsonEncode(body) : null,
          headers: hasBody
              ? const <String, String>{'Content-Type': 'application/json'}
              : const <String, String>{},
        ),
      );
      final String text = await response.readAsString();
      Object? decoded;
      try {
        decoded = text.isEmpty ? null : jsonDecode(text);
      } on FormatException {
        decoded = text;
      }
      if (response.statusCode >= 400) {
        final String message = decoded is Map && decoded['error'] != null
            ? '${decoded['error']}'
            : text;
        throw CtlFailure(response.statusCode, switch (response.statusCode) {
          400 => 'bad_request',
          403 => 'forbidden',
          404 => 'not_found',
          409 => 'conflict',
          422 => 'rejected',
          503 => 'unavailable',
          _ => 'internal',
        }, message);
      }
      return decoded ?? const <String, Object?>{'ok': true};
    };

/// 测试用：只挂一组端点（`AdminBackups.register` 这类）的路由表上分发一个请求。
/// 这组端点里没有路由收它回 null；处理器抛的错原样抛给测试。
Future<shelf.Response?> routeAdminGroup(
  void Function(AdminRouteTable table) register,
  shelf.Request request,
) async {
  final AdminRouteTable table = AdminRouteTable(
    onError: (Object error, StackTrace stack, String method, String path) =>
        Error.throwWithStackTrace(error, stack),
  );
  register(table);
  final String path = '/${request.url.path}';
  final bool routed = table.routes.any(
    (CtlRoute r) => r.acceptsMethod(request.method) && r.match(path) != null,
  );
  return routed ? table.handle(request) : null;
}
