part of '../fushi_sync_server.dart';

/// 统一流票的三条路由（设计 docs/specs/2026-11-23-interconnect-music-library-design.md §3.5 / §4.3；端点表
/// 见 host_routes.part.dart 的 `libraryMediaStreams` 模块）：
///
/// - `POST /api/library/media/streamurl` `{kind, id}` → `{url, ticket}`（Basic）；
/// - `GET|HEAD /api/library/media/stream?token=`（免 Basic，门是 URL 里的票）；
/// - `POST /api/library/media/streamrelease?ticket=` → 204（Basic，幂等）。
///
/// 视频不经这里签发（要带转码档 / 集号 / 蓝光段表），仍走 `/api/library/videos/<id>/streamurl` 老路径，
/// 但票在同一张 [LibraryMediaStreams] 表里，吊销 / 释放 / TTL / 上限同一套。
/// 一条已过门的统一流票请求：票 + 它那个种类的解析器。
typedef _MediaStreamAccess = ({
  LibraryMediaGrant grant,
  LibraryMediaResolver resolver,
});

extension _MediaStreamsDomain on FushiSyncServer {
  /// `POST streamrelease?ticket=`：释放一张统一流票。
  shelf.Response _releaseLibraryMediaStream(
    shelf.Request request,
    InterconnectCaller caller,
  ) {
    final String? ticket = request.url.queryParameters['ticket'];
    if (ticket == null || ticket.isEmpty) {
      return shelf.Response(400, body: 'Missing ticket');
    }
    final LibraryMediaGrant? grant = _mediaStreams[ticket];
    // 只有签发者能释放自己的票（票值本身就是秘密，这是多一道门）；视频票走视频的老释放路径，
    // 那里要连带取消转码工作。票已不在 → 幂等 204。
    if (grant != null &&
        grant.kind != LibraryMediaStreamKind.video &&
        grant.issuer == caller.credentialFingerprint) {
      _mediaStreams.release(kind: grant.kind, id: grant.id, ticket: ticket);
    }
    return shelf.Response(204);
  }

  Future<shelf.Response> _issueLibraryMediaStream(
    shelf.Request request,
    InterconnectCaller caller,
  ) async {
    final Object? body;
    try {
      body = jsonDecode(await request.readAsString());
    } on FormatException {
      return shelf.Response(400, body: 'Invalid JSON');
    }
    if (body is! Map<String, dynamic>) {
      return shelf.Response(400, body: 'Invalid JSON');
    }
    final LibraryMediaStreamKind? kind = LibraryMediaStreamKind.fromWire(
      body['kind'] as String?,
    );
    final Object? id = body['id'];
    if (kind == null || id is! String || id.isEmpty) {
      return shelf.Response(400, body: 'Missing kind / id');
    }
    final LibraryMediaResolver? resolver = _mediaStreams.resolverFor(kind);
    if (resolver == null) {
      return shelf.Response.notFound('Stream kind not offered');
    }
    // 种类专属参数（音乐的码率上限等）：只收 JSON 对象，原样记在票上，取流时再交给解析器。
    final Object? rawOptions = body['options'];
    final Map<String, Object?> options = rawOptions is Map<String, dynamic>
        ? Map<String, Object?>.unmodifiable(rawOptions)
        : const <String, Object?>{};
    final String? ticket = request.headers[MusicLibraryHostModule.ticketHeader];
    final LibraryMediaResolver? scoped =
        ticket != null &&
            (kind == LibraryMediaStreamKind.musicTrack ||
                kind == LibraryMediaStreamKind.musicVideo)
        ? _musicModule.sessionResolver(ticket, caller, kind)
        : null;
    final LibraryMediaSource? source;
    try {
      source = await (scoped ?? resolver)((id: id, options: options));
    } on LibraryMediaUnavailable catch (e) {
      return shelf.Response(e.status, body: e.message);
    }
    if (source == null) return shelf.Response.notFound('Media not found');
    // BUG-4393：票记签发凭据，取流时对照当前快照（吊销即连带作废）。
    final String token = _mediaStreams.issue(
      kind: kind,
      id: id,
      issuer: caller.credentialFingerprint,
      options: scoped == null ? options : _MusicStreamScope(scoped, options),
    );
    final Uri url = request.requestedUri.replace(
      path: kLibraryMediaStreamPath,
      queryParameters: <String, String>{'token': token},
    );
    return jsonResponse(<String, dynamic>{
      ...source.info,
      'url': url.toString(),
      'ticket': token,
    });
  }

  /// 统一流票的门（端点表的票据校验器）：票在、它的种类有人提供、签发它的凭据仍有效才放行。
  Future<_MediaStreamAccess?> _admitLibraryMediaStream(
    InterconnectRequest r,
  ) async {
    _mediaStreams.prune();
    final String? token = r.raw.url.queryParameters['token'];
    if (token == null || token.isEmpty) return null;
    final LibraryMediaGrant? grant = _mediaStreams[token];
    final LibraryMediaResolver? resolver = grant == null
        ? null
        : _mediaStreams.resolverFor(grant.kind);
    if (grant == null || resolver == null) return null;
    if (!await _issuerStillValid(grant.issuer)) {
      _mediaStreams.drop(token);
      return null;
    }
    return (grant: grant, resolver: resolver);
  }

  Future<shelf.Response> _serveLibraryMediaStream(
    shelf.Request request,
    _MediaStreamAccess access,
  ) async {
    final LibraryMediaGrant grant = access.grant;
    final _MusicStreamScope? scope = switch (grant.options) {
      final _MusicStreamScope s => s,
      _ => null,
    };
    final LibraryMediaResolver resolver = scope?.resolver ?? access.resolver;
    // 只认票上的 id 与参数，不认 URL 里的任何东西。
    final Object? options = scope?.options ?? grant.options;
    final LibraryMediaSource? source;
    try {
      source = await resolver((
        id: grant.id,
        options: options is Map<String, Object?>
            ? options
            : const <String, Object?>{},
      ));
    } on LibraryMediaUnavailable catch (e) {
      return shelf.Response(e.status, body: e.message);
    }
    final File file;
    switch (source) {
      case null:
        return shelf.Response.notFound('Media not found');
      case LibraryMediaUpstream():
        return relayLibraryMediaUpstream(source, request);
      case LibraryMediaFile():
        file = source.file;
    }
    final String etag;
    try {
      etag = await videoFileEtag(file);
    } on FileSystemException {
      return shelf.Response.notFound('Media not found');
    }
    // 播放器的盲 Range（seek）不带 If-Range，照常 206；原样直出，不转码（bit-perfect）。
    return serveFileWithRange(
      file,
      request,
      etag: etag,
      ifRangeRequired: false,
      playback: true,
    );
  }
}

final class _MusicStreamScope {
  const _MusicStreamScope(this.resolver, this.options);
  final LibraryMediaResolver resolver;
  final Map<String, Object?> options;
}
