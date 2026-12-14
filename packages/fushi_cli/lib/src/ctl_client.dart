import 'dart:io';

import 'package:fushi_cli/src/ctl_endpoint.dart';
import 'package:fushi_cli/src/ctl_http_transport.dart';
import 'package:fushi_cli/src/ctl_protocol.dart';
import 'package:fushi_cli/src/ctl_transport.dart';
import 'package:fushi_net_trust/fushi_net_trust.dart';

export 'package:fushi_cli/src/ctl_transport.dart'
    show CtlException, kCtlErrorUnreachable;

/// 本机控制通道的传输实现。只会访问 127.0.0.1，必须直连，避免把 Bearer
/// token 交给环境变量 HTTP_PROXY 指向的代理。外部传入的客户端仍由调用方管理。
class CtlClient extends CtlHttpTransport {
  CtlClient(this.endpoint, {HttpClient? httpClient, super.onIgnoredParams})
    : super(
        baseUri: endpoint.baseUri,
        authorization: 'Bearer ${endpoint.token}',
        httpClient:
            httpClient ??
            (createTrustedHttpClient()
              ..connectionTimeout = const Duration(seconds: 3)
              ..findProxy = (Uri _) => 'DIRECT'),
        ownsHttp: httpClient == null,
      );

  final CtlEndpoint endpoint;

  Future<CtlAppStatus> status() async =>
      CtlAppStatus.fromJson(await _send('GET', kCtlStatusPath));

  /// 返回 app 认定的目标种类。
  Future<CtlOpenKind?> open(String target) async {
    final Map<String, Object?> body = await _send(
      'POST',
      kCtlOpenPath,
      body: <String, Object?>{'target': target},
    );
    return CtlOpenKind.fromWire(body['kind'] as String?);
  }

  Future<void> lookup(String word) async {
    await _send('POST', kCtlLookupPath, body: <String, Object?>{'word': word});
  }

  Future<void> quit() async {
    await _send('POST', kCtlQuitPath);
  }

  Future<Map<String, Object?>> _send(
    String method,
    String path, {
    Map<String, Object?>? body,
  }) async {
    final Object? decoded = await call(method, path, body: body);
    return decoded is Map<String, Object?>
        ? decoded
        : const <String, Object?>{};
  }

  // 发现文件指向的端口可能被其它程序复用。非 JSON 不能视作命令执行成功。
  @override
  Never nonJsonResponse(int status, String text) =>
      throw CtlException('protocol', statusCode: status, message: text);

  @override
  CtlException httpFailure(
    int status,
    String reason,
    String text,
    Object? body,
  ) {
    final Map<String, Object?> error = body is Map<String, Object?>
        ? body
        : const <String, Object?>{};
    return CtlException(
      error['error'] as String? ?? 'http_$status',
      statusCode: status,
      message: error['message'] as String?,
      body: body,
    );
  }

  @override
  CtlException connectionFailure(String method, Uri uri, Exception error) =>
      CtlException(
        kCtlErrorUnreachable,
        message: switch (error) {
          SocketException() => error.message,
          HttpException() => error.message,
          _ => error.toString(),
        },
      );
}
