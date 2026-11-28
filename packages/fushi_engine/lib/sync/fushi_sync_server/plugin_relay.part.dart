part of '../fushi_sync_server.dart';

/// 互联「插件中继」端点（协议与门见 `interconnect_plugin_relay.dart` 文件头）。
extension _FushiSyncServerPluginRelay on FushiSyncServer {
  /// 「我的设备」判定：端点表的 `pluginRelayGate` 与流票校验（[_admitPluginRelayStream]）共用。
  Future<bool> _isPluginRelayOwner(String peerToken) async =>
      await pluginRelayHost?.isOwnerDevicePeer(peerToken) ?? false;

  /// host 开关关着时的拒绝；开着回 null。门（已装配 → HTTPS → 已配对 → 「我的设备」）声明在端点表上。
  Future<shelf.Response?> _pluginRelayDisabled(
    InterconnectPluginRelayHost host,
  ) async => await host.isPluginRelayEnabled()
      ? null
      : _pluginRelayError(403, 'disabled');

  /// `GET /api/interconnect/plugin-relay`：可代跑的插件目录。
  Future<shelf.Response> _handlePluginRelayCatalog() async {
    final InterconnectPluginRelayHost? host = pluginRelayHost;
    if (host == null) {
      return interconnectDenialResponse(InterconnectDenial.notAvailable);
    }
    final shelf.Response? refused = await _pluginRelayDisabled(host);
    if (refused != null) return refused;
    return _pluginRelayJson(<String, Object?>{
      'plugins': await host.pluginRelayCatalog(),
    });
  }

  /// 三条 POST 端点（invoke / covers / media）共用的前后段：host 开关、JSON 体、`plugin` 字段，以及把
  /// 插件侧错误翻成 `{error, message}`。[run] 是各端点自己的那一段。
  Future<shelf.Response> _pluginRelayCall(
    shelf.Request request,
    Future<shelf.Response> Function(
      InterconnectPluginRelayHost host,
      String plugin,
      Map<String, Object?> body,
    )
    run,
  ) async {
    final InterconnectPluginRelayHost? host = pluginRelayHost;
    if (host == null) {
      return interconnectDenialResponse(InterconnectDenial.notAvailable);
    }
    final shelf.Response? refused = await _pluginRelayDisabled(host);
    if (refused != null) return refused;
    final Map<String, Object?> body;
    try {
      final Object? decoded = jsonDecode(await readBoundedBodyString(request));
      if (decoded is! Map) throw const FormatException('object body required');
      body = decoded.cast<String, Object?>();
    } on FormatException {
      return _pluginRelayError(400, kPluginRelayBadRequest);
    }
    final Object? plugin = body['plugin'];
    if (plugin is! String || plugin.isEmpty) {
      return _pluginRelayError(400, kPluginRelayBadRequest);
    }
    try {
      return await run(host, plugin, body);
    } on InterconnectPluginRelayError catch (e) {
      return _pluginRelayError(
        e.code == kPluginRelayNotAvailable ? 404 : 422,
        e.code,
        e.message,
      );
    }
  }

  /// `POST …/invoke {plugin, method, args}`。
  Future<shelf.Response> _handlePluginRelayInvoke(shelf.Request request) =>
      _pluginRelayCall(request, (
        InterconnectPluginRelayHost host,
        String plugin,
        Map<String, Object?> body,
      ) async {
        final Object? m = body['method'];
        final Object args = body['args'] ?? const <String, Object?>{};
        if (m is! String || m.isEmpty || args is! Map) {
          return _pluginRelayError(400, kPluginRelayBadRequest);
        }
        final Object? value = await host.pluginRelayInvoke(
          plugin,
          m,
          args.cast<String, Object?>(),
        );
        return _pluginRelayJson(<String, Object?>{'value': value});
      });

  /// `POST …/covers {plugin, urls}`。
  Future<shelf.Response> _handlePluginRelayCovers(shelf.Request request) =>
      _pluginRelayCall(request, (
        InterconnectPluginRelayHost host,
        String plugin,
        Map<String, Object?> body,
      ) async {
        final Object? urls = body['urls'];
        if (urls is! List || urls.length > 500) {
          return _pluginRelayError(400, kPluginRelayBadRequest);
        }
        final Map<String, String> ok = await host.pluginRelayCheckCovers(
          plugin,
          <String>[
            for (final Object? u in urls)
              if (u is String) u,
          ],
        );
        return _pluginRelayJson(<String, Object?>{'covers': ok});
      });

  /// `POST …/media {plugin, url, headers}` → 一张流票。[caller] 是门产出的「我的设备」凭证：流票记它的
  /// 口令，取流时据此复核。
  Future<shelf.Response> _handlePluginRelayMedia(
    shelf.Request request,
    InterconnectOwnerCaller caller,
  ) => _pluginRelayCall(request, (
    InterconnectPluginRelayHost host,
    String plugin,
    Map<String, Object?> body,
  ) async {
    final Object? url = body['url'];
    final Object headers = body['headers'] ?? const <String, Object?>{};
    if (url is! String || url.isEmpty || headers is! Map) {
      return _pluginRelayError(400, kPluginRelayBadRequest);
    }
    final InterconnectPluginRelayMediaTarget target = await host
        .pluginRelayResolveMedia(plugin, url, <String, String>{
          for (final MapEntry<Object?, Object?> e in headers.entries)
            if (e.key is String && e.value is String)
              e.key! as String: e.value! as String,
        });
    final String ticket = _pluginRelayTickets.issue(target, caller.peerToken);
    return _pluginRelayJson(<String, Object?>{
      'path': '$kInterconnectPluginRelayStreamPrefix$ticket',
    });
  });

  /// 流票的门（端点表的票据校验器）：票在、且签发它的凭据此刻仍是已配对的「我的设备」才放行——签发
  /// 之后凭据被吊销或不再是「我的设备」，票一并失效。
  Future<InterconnectPluginRelayMediaTarget?> _admitPluginRelayStream(
    InterconnectRequest r,
  ) async {
    final String ticket = r.path.substring(
      kInterconnectPluginRelayStreamPrefix.length,
    );
    final ({InterconnectPluginRelayMediaTarget target, String peerToken})?
    entry = ticket.isEmpty || ticket.contains('/')
        ? null
        : _pluginRelayTickets.lookup(ticket);
    if (entry == null) return null;
    if (!await _isPairedPeerToken(entry.peerToken) ||
        !await _isPluginRelayOwner(entry.peerToken)) {
      return null;
    }
    return entry.target;
  }

  /// GET / HEAD 流票：免 Basic（播放器带不了 Authorization），门是流票（[_admitPluginRelayStream]）。
  Future<shelf.Response> _servePluginRelayStream(
    shelf.Request request,
    InterconnectPluginRelayMediaTarget target,
  ) async {
    final InterconnectPluginRelayHost? host = pluginRelayHost;
    if (host == null) {
      return interconnectDenialResponse(InterconnectDenial.notAvailable);
    }
    final shelf.Response? refused = await _pluginRelayDisabled(host);
    if (refused != null) return refused;
    final String method = request.method.toUpperCase();
    final InterconnectPluginRelayUpstream upstream;
    try {
      upstream = await host.pluginRelayOpenMedia(
        target,
        range: request.headers['range'],
        head: method == 'HEAD',
      );
    } on InterconnectPluginRelayError catch (e) {
      return _pluginRelayError(502, e.code, e.message);
    }
    return shelf.Response(
      upstream.statusCode,
      body: method == 'HEAD' ? null : upstream.body,
      headers: <String, String>{
        ...upstream.headers,
        'Cache-Control': 'no-store',
      },
      // 媒体流不进 gzip / 不缓冲：按块直接写给播放器。
      context: const <String, Object>{'shelf.io.buffer_output': false},
    );
  }
}

/// 是否为插件中继的流票路径（端点表用它登记免 Basic 的取流路由，流票由那条路由的门校验）。
bool _isPluginRelayStreamPath(String path) =>
    path.startsWith(kInterconnectPluginRelayStreamPrefix) &&
    path.length > kInterconnectPluginRelayStreamPrefix.length;

shelf.Response _pluginRelayJson(Map<String, Object?> body) => shelf.Response.ok(
  jsonEncode(body),
  headers: const <String, String>{
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
  },
);

shelf.Response _pluginRelayError(int status, String code, [String? message]) =>
    shelf.Response(
      status,
      body: jsonEncode(<String, String>{'error': code, 'message': ?message}),
      headers: const <String, String>{
        'content-type': 'application/json',
        'Cache-Control': 'no-store',
      },
    );
