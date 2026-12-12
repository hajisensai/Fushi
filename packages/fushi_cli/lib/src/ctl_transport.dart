import 'package:fushi_cli/src/ctl_protocol.dart';

/// [code] 是供 CLI 决定退出码的短码。[body] 保存服务端的原始错误上下文。
class CtlException implements Exception {
  const CtlException(this.code, {this.statusCode, this.message, this.body});

  final String code;
  final int? statusCode;
  final String? message;
  final Object? body;

  bool get isNotReady => code == kCtlErrorNotReady;
  bool get isUnreachable => code == kCtlErrorUnreachable;

  @override
  String toString() =>
      'CtlException($code${statusCode == null ? '' : ', HTTP $statusCode'}'
      '${message == null ? '' : ': $message'})';
}

const String kCtlErrorUnreachable = 'unreachable';

/// 同一个命令可经桌面控制通道、服务端 admin 或互联 host 执行。
/// 路径、认证和 HTTP 错误转为结构化错误码都由具体传输负责。
/// 客户端由建立连接的一方关闭，交互命令可连续复用。
abstract interface class CtlTransport {
  Future<Object?> call(
    String method,
    String path, {
    Map<String, String>? query,
    Map<String, Object?>? body,
  });

  void close();
}
