import 'package:http/http.dart' as http;

/// [refused] 里的主机像「连接被拒」一样失败：**不读请求体**就抛。真实 `IOClient` 在
/// `openUrl` 建连失败时也还没开始写请求体；互联通道据此区分「确定没送到」（换下一条
/// 地址、非幂等请求也可重发）与「请求体已开始写出、可能已送到」。
///
/// 不要用 `MockClient` 模拟建连失败：它先把请求体读完才调处理器，在通道看来连接已经
/// 建立、请求体已经写出——模拟出来的是「发出后断开」，不是「连不上」。
///
/// [refused] 为 null = 所有主机都被拒（此时不需要 [inner]）；否则其余主机交给 [inner]。
class RefuseConnectClient extends http.BaseClient {
  RefuseConnectClient(this.refused, [this.inner])
    : assert(refused == null || inner != null, '被放行的主机要有 inner client');

  /// 被拒的主机；null = 全部。
  final Set<String>? refused;
  final http.Client? inner;

  /// 每台主机被拒的次数。
  final Map<String, int> refusedHits = <String, int>{};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final Set<String>? hosts = refused;
    if (hosts == null || hosts.contains(request.url.host)) {
      refusedHits.update(request.url.host, (int n) => n + 1, ifAbsent: () => 1);
      return Future<http.StreamedResponse>.error(
        http.ClientException('Connection refused', request.url),
      );
    }
    return inner!.send(request);
  }
}
