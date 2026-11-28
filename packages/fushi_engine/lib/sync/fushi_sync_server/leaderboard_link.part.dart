part of '../fushi_sync_server.dart';

/// 「跟随已配对设备自动登录 Fushi 账户」端点（协议与门见
/// `interconnect_leaderboard_link.dart` 文件头）。
extension _FushiSyncServerLeaderboardLink on FushiSyncServer {
  /// POST [kInterconnectLeaderboardLinkPath] {pubkey, time, proof}。门（已装配 → HTTPS → 已配对 →
  /// 「我的设备」）声明在端点表上（host_routes.part 的 `leaderboardLinkGate`），能力位从同一份声明派生；
  /// 这里只剩 host 开关。
  Future<shelf.Response> _handleInterconnectLeaderboardLink(
    shelf.Request request,
  ) async {
    final InterconnectLeaderboardLinkHost? host = leaderboardLinkHost;
    if (host == null) {
      return interconnectDenialResponse(InterconnectDenial.notAvailable);
    }
    if (!await host.isInterconnectLeaderboardLinkEnabled()) {
      return _leaderboardLinkError(
        403,
        InterconnectLeaderboardLinkError.disabled,
      );
    }
    final BytesBuilder bytes = BytesBuilder(copy: false);
    await for (final List<int> chunk in request.read()) {
      bytes.add(chunk);
      if (bytes.length > kInterconnectLeaderboardLinkMaxBody) {
        return shelf.Response(413);
      }
    }
    final LeaderboardDeviceLinkRequest link;
    try {
      final Object? decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
      if (decoded is! Map<String, dynamic>) throw const FormatException();
      link = LeaderboardDeviceLinkRequest.fromJson(decoded);
    } on FormatException {
      return _leaderboardLinkError(
        400,
        InterconnectLeaderboardLinkError.badRequest,
      );
    }
    // 本地预检持有证明：伪造请求不必消耗服务端的限流额度。
    if (!link.verifyProof()) {
      return _leaderboardLinkError(
        400,
        InterconnectLeaderboardLinkError.badRequest,
      );
    }
    try {
      final InterconnectLeaderboardLinkResult result = await host
          .linkLeaderboardDevice(link);
      return jsonResponse(result.toJson());
    } on InterconnectLeaderboardLinkException catch (e) {
      return _leaderboardLinkError(e.status, e.code);
    }
  }
}

shelf.Response _leaderboardLinkError(int status, String code) => shelf.Response(
  status,
  body: jsonEncode(<String, String>{'error': code}),
  headers: const <String, String>{
    'content-type': 'application/json',
    'Cache-Control': 'no-store',
  },
);
