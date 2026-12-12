import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/src/ctl_protocol.dart';
import 'package:fushi_cli/src/ctl_transport.dart';

/// app、admin 和互联共用的 HTTP 通道。由各端装配带正确代理与证书策略的
/// [httpClient]，以及认证头和路径。命令只依赖 [CtlTransport]。
abstract class CtlHttpTransport implements CtlTransport {
  CtlHttpTransport({
    required this.baseUri,
    required HttpClient httpClient,
    required String authorization,
    bool ownsHttp = true,
    Duration? requestTimeout,
    this.onIgnoredParams,
  }) : _http = httpClient,
       _authorization = authorization,
       _ownsHttp = ownsHttp,
       _requestTimeout = requestTimeout;

  final Uri baseUri;
  final HttpClient _http;
  final String _authorization;
  final bool _ownsHttp;
  final Duration? _requestTimeout;

  /// 宿主在 [kCtlIgnoredParamsHeader] 列出了被忽略的未声明参数。
  final void Function(String method, String path, List<String> names)?
  onIgnoredParams;

  /// 传入的路径段已由调用方编码。反向代理可以给入口 URL 加路径前缀。
  String routePath(String path) => path;

  @override
  Future<Object?> call(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
  }) => sendRequest(
    method,
    path,
    query: query,
    write: (HttpClientRequest request) async {
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.add(utf8.encode(jsonEncode(body)));
      }
    },
  );

  Future<T> _timed<T>(Future<T> operation) {
    final Duration? limit = _requestTimeout;
    return limit == null ? operation : operation.timeout(limit);
  }

  /// JSON、分块上传和文件流只在 [write] 有区别。只给建连、等响应和读响应
  /// 分别计时，大文件上传本身不受响应超时限制。
  Future<Object?> sendRequest(
    String method,
    String path, {
    required Future<void> Function(HttpClientRequest request) write,
    Map<String, String>? query,
  }) async {
    final String base = baseUri.path;
    final String prefix = base.endsWith('/')
        ? base.substring(0, base.length - 1)
        : base;
    final String route = routePath(path);
    final Uri uri = baseUri.replace(
      path: route.startsWith('/') ? '$prefix$route' : '$prefix/$route',
      queryParameters: query == null || query.isEmpty ? null : query,
    );
    final HttpClientResponse response;
    final String text;
    try {
      final HttpClientRequest request = await _timed(
        _http.openUrl(method, uri),
      );
      request.headers.set(HttpHeaders.authorizationHeader, _authorization);
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      await write(request);
      response = await _timed(request.close());
      if (onIgnoredParams != null) {
        final String? ignored = response.headers.value(kCtlIgnoredParamsHeader);
        if (ignored != null && ignored.isNotEmpty) {
          onIgnoredParams!(method, path, ignored.split(','));
        }
      }
      text = await _timed(utf8.decodeStream(response));
    } on TimeoutException catch (error) {
      throw connectionFailure(method, uri, error);
    } on HandshakeException catch (error) {
      throw connectionFailure(method, uri, error);
    } on SocketException catch (error) {
      throw connectionFailure(method, uri, error);
    } on HttpException catch (error) {
      throw connectionFailure(method, uri, error);
    }
    Object? decoded;
    if (text.isNotEmpty) {
      try {
        decoded = jsonDecode(text);
      } on FormatException {
        decoded = nonJsonResponse(response.statusCode, text);
      }
    }
    if (response.statusCode >= 200 && response.statusCode < 300) return decoded;
    throw httpFailure(
      response.statusCode,
      response.reasonPhrase,
      text,
      decoded,
    );
  }

  Object? nonJsonResponse(int status, String text);

  CtlException httpFailure(
    int status,
    String reason,
    String text,
    Object? body,
  );

  CtlException connectionFailure(String method, Uri uri, Exception error);

  @override
  void close() {
    if (_ownsHttp) _http.close(force: true);
  }
}
