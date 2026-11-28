part of '../fushi_sync_server.dart';

extension _FushiSyncServerGameStream on FushiSyncServer {
  /// 门（已装配 → HTTPS → 已配对设备）声明在端点表上（host_routes.part 的 `gameStreamGate`）；这里
  /// 拿到的 [caller] 已是当前已配对的设备。
  Future<shelf.Response> _handleGameStream(
    shelf.Request request,
    String method,
    String reqPath,
    InterconnectPairedCaller caller,
  ) async {
    final FushiRemoteGameStreamService? service = _gameStreamService;
    if (service == null) {
      return interconnectDenialResponse(InterconnectDenial.notAvailable);
    }
    shelf.Request routed = request;
    if (method == 'POST' && GameStreamEndpoint.carriesMineBody(reqPath)) {
      final shelf.Request? rewritten = await _resolveGameStreamMineAudio(
        request,
      );
      if (rewritten == null) {
        return shelf.Response(413, body: 'Game-stream mine body too large');
      }
      routed = rewritten;
    }
    return service.handleRequest(
      routed,
      method,
      reqPath,
      // 归属键是活凭据的确定性哈希——不要写进日志。
      peerIdentity: caller.peerIdentity,
    );
  }

  /// The receiver's popup resolves word audio on the phone: a pinned host
  /// token materialized into a phone-local file, a host token URL, or an
  /// external http(s) source. Only the last is usable on the host as-is, so
  /// the others are resolved again here (token bytes first, then the host's
  /// own audio sources by expression/reading). An unresolvable reference is
  /// dropped instead of letting the host read a path the phone named.
  /// Returns null when the body exceeds the mine size limit.
  Future<shelf.Request?> _resolveGameStreamMineAudio(
    shelf.Request request,
  ) async {
    const int maxBytes = 8 * 1024 * 1024;
    // BytesBuilder 按字节存；List<int>.addAll 每字节占一个 8 字节槽，8 MiB 的体
    // 会吃掉 64 MiB。
    final BytesBuilder bytes = BytesBuilder(copy: false);
    await for (final List<int> chunk in request.read()) {
      if (bytes.length + chunk.length > maxBytes) return null;
      bytes.add(chunk);
    }
    final String raw = utf8.decode(bytes.takeBytes(), allowMalformed: true);
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      decoded = null;
    }
    final Object? fields = decoded is Map ? decoded['fields'] : null;
    final Object? audio = fields is Map ? fields['audio'] : null;
    if (decoded is! Map || fields is! Map || audio is! String) {
      return request.change(body: raw);
    }
    final String? tokenId = remoteAudioTokenIdFromRef(audio);
    final bool usable =
        tokenId == null &&
        (audio.startsWith('https://') ||
            audio.startsWith('http://') ||
            audio.startsWith('data:audio/'));
    if (audio.isEmpty || usable) return request.change(body: raw);
    final String expression = fields['expression']?.toString() ?? '';
    final String reading = fields['reading']?.toString() ?? '';
    String? resolved;
    try {
      if (tokenId != null) {
        resolved = await _lookupRoutes.resolveMineWordAudio(
          tokenId,
          expression: expression,
          reading: reading,
        );
      } else if (expression.trim().isNotEmpty) {
        final RemoteAudioLookup? found = await _remoteLookupService
            ?.lookupAudio(expression: expression, reading: reading);
        if (found != null) resolved = remoteAudioLookupToDataUri(found);
      }
    } catch (error, stack) {
      engineLog.log('GameStream.mineAudio', error, stack);
    }
    final Map<String, dynamic> body = Map<String, dynamic>.from(decoded);
    body['fields'] = <String, dynamic>{
      ...Map<String, dynamic>.from(fields),
      'audio': resolved ?? '',
    };
    return request.change(body: jsonEncode(body));
  }
}
