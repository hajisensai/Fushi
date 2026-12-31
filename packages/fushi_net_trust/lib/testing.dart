/// 测试专用：把 [HttpClient] 的所有连接接到指定的 socket。生产代码不要 import。
library;

import 'dart:io';

/// 让 [client] 的每条连接（含 https）都由 [connect] 建立，通常接到本机的假服务器。
///
/// 只设 `connectionFactory` 不够：Dart 的 [HttpClient] 默认读 `HTTPS_PROXY` 环境变量，
/// 跑测试的机器设了代理时，https 请求会先发 `CONNECT` 要隧道，假服务器收到的就不是被测
/// 请求，用例以超时或握手失败告终。所以这里同时改成直连。
void connectOnlyTo(
  HttpClient client,
  Future<ConnectionTask<Socket>> Function() connect,
) {
  client
    ..findProxy = ((Uri _) => 'DIRECT')
    ..connectionFactory = (Uri _, String? _, int? _) => connect();
}
