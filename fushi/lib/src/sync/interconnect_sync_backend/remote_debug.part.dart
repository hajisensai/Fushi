part of '../interconnect_sync_backend.dart';

/// 限时远程调试的 client 端点（拍板台 Q-VhIhw-1v；协议见 engine
/// `sync/remote_debug/remote_debug_protocol.dart`）：
///
/// - 拉所连 host 的状态与日志（host 自己打开了调试窗口时）；
/// - 本机打开了调试窗口时，把本机日志推进所连 host 的收件箱。
///
/// host 窗口关着 / 老 host 没有这些端点都回 404：一律抛 [RemoteDebugUnavailable]，
/// 调用方据此显示「主机没开远程调试」或停止推送。其余错误按同步层的统一口径抛。
mixin _RemoteDebugEndpoints on _InterconnectSession, _HostServiceEndpoints {
  /// 所连 host 的只读状态。
  Future<Map<String, String?>> getRemoteDebugHostStatus({
    required SyncRepository repo,
  }) async {
    await _reloadSessionFrom(repo);
    await _ensureResolved();
    final _HostReply res = await _send(
      _request(
        'GET',
        '$_apiBase${InterconnectRemoteDebugOps.status.fillPath()}',
      ),
    );
    _checkRemoteDebugReply(
      res,
      'GET ${InterconnectRemoteDebugOps.status.fillPath()}',
    );
    // 状态是诊断用的开放键值：值一律按文本收（嵌套值摊平成文本；对端数据不可信）。
    return res.decodeObject(
      (Map<String, dynamic> json) => <String, String?>{
        for (final MapEntry<String, dynamic> e in json.entries)
          e.key: e.value == null ? null : '${e.value}',
      },
    );
  }

  /// 所连 host 的日志一页。
  Future<RemoteDebugLogPage> getRemoteDebugHostLogs({
    required SyncRepository repo,
    required int after,
    String? epoch,
    int? limit,
  }) async {
    await _reloadSessionFrom(repo);
    await _ensureResolved();
    final Uri uri =
        Uri.parse(
          '$_apiBase${InterconnectRemoteDebugOps.logs.fillPath()}',
        ).replace(
          queryParameters: <String, String>{
            RemoteDebugOps.after.name: '$after',
            if (epoch != null) RemoteDebugOps.epoch.name: epoch,
            if (limit != null) RemoteDebugOps.limit.name: '$limit',
          },
        );
    final _HostReply res = await _send(_request('GET', uri.toString()));
    _checkRemoteDebugReply(
      res,
      'GET ${InterconnectRemoteDebugOps.logs.fillPath()}',
    );
    return res.decode((Object? json) {
      final RemoteDebugLogPage? page = RemoteDebugLogPage.fromJson(json);
      if (page == null) throw const FormatException('bad remote debug page');
      return page;
    });
  }

  /// 把一批本机日志推进所连 host 的收件箱。没配对 host → [SyncAuthError]
  /// （`pairingNotConfigured`）；host 不收 → [RemoteDebugUnavailable]。[reload] = 先按
  /// [repo] 重载会话（每个窗口的第一次推要；之后不要：每 3 秒读一次配对表不划算）。
  Future<void> pushRemoteDebugBatch({
    required SyncRepository repo,
    required RemoteDebugPushBatch batch,
    required bool reload,
  }) async {
    if (reload) await _reloadSessionFrom(repo);
    await _ensureResolved();
    final _HostRequest req = _request(
      'POST',
      '$_apiBase${InterconnectRemoteDebugOps.inbox.fillPath()}',
    );
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.add(utf8.encode(jsonEncode(batch.toJson())));
    final _HostReply res = await _send(req);
    _checkRemoteDebugReply(
      res,
      'POST ${InterconnectRemoteDebugOps.inbox.fillPath()}',
    );
  }

  void _checkRemoteDebugReply(_HostReply res, String label) {
    if (res.statusCode < 400) return;
    if (res.statusCode == 404) throw const RemoteDebugUnavailable();
    _checkStatus(res.statusCode, label, serverReason: res.errorBody);
  }
}

/// 所连 host 此刻不提供远程调试：它的调试窗口关着（拉），或它是不认识这些端点的老
/// host / 无头服务端（拉、推）。
final class RemoteDebugUnavailable implements Exception {
  const RemoteDebugUnavailable();

  @override
  String toString() => 'RemoteDebugUnavailable';
}
