/// 命令没自己处理的环境错误（网络断开、超时、文件读写、外部程序起不来）→ 退出码与一句原因。
///
/// 只认这几类：其余的（状态错、类型错、解析错……）是程序自己的问题，总入口让它带着堆栈
/// 照常崩出来，不在这里翻成一句「失败」。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_cli/cli_output.dart';
import 'package:http/http.dart' as http;

/// [error] 是环境错误时给出退出码与原因（69 = 依赖 / 网络不可用，1 = 文件读写失败），
/// 不是返回 null。
({ExitCode code, String message})? describeCliEnvironmentError(Object error) {
  String because(String? message, [OSError? os]) => <String>[
    if (message != null && message.isNotEmpty) message,
    if (os != null && os.message.isNotEmpty) os.message,
  ].join(': ');
  // 带地址的错误只报主机：查询串里可能有 key / token。
  String at(Uri? uri) =>
      uri == null || uri.host.isEmpty ? '' : ' (${uri.host})';
  ({ExitCode code, String message}) network(String reason) => (
    code: kExitUnavailable,
    message: tr('网络错误: $reason', 'Network error: $reason'),
  );
  return switch (error) {
    TimeoutException() => network(tr('超时', 'timed out')),
    SocketException(:final InternetAddress? address, :final int? port) => network(
      '${because(error.message, error.osError)}'
      '${address == null ? '' : ' (${address.host}${port == null ? '' : ':$port'})'}',
    ),
    TlsException() => network(because(error.message, error.osError)),
    HttpException() => network('${error.message}${at(error.uri)}'),
    http.ClientException() => network('${error.message}${at(error.uri)}'),
    WebSocketException() => network(error.message),
    ProcessException() => (
      code: kExitUnavailable,
      message: tr(
        '起不来 ${error.executable}: ${error.message}',
        'Cannot run ${error.executable}: ${error.message}',
      ),
    ),
    FileSystemException(:final String? path) => (
      code: kExitFailure,
      message: tr(
        '文件读写失败: ${because(error.message, error.osError)}${path == null ? '' : ' ($path)'}',
        'File error: ${because(error.message, error.osError)}${path == null ? '' : ' ($path)'}',
      ),
    ),
    _ => null,
  };
}
