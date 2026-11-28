part of '../fushi_sync_server.dart';

/// 互联「来源共享」端点（协议与门见 `interconnect_source_share.dart` 文件头）。
///
/// 载荷带服务器密码 / API key 与插件包：门（已装配 → HTTPS → 已配对 → 「我的设备」）声明在端点表上
/// （host_routes.part 的 `sourceShareGate`），没有写方法；这里只剩 host 开关。拒绝一律带短码
/// `{error}`，client 据此区分「关着」与「不是我的设备」，不当成故障反复重试。
extension _FushiSyncServerSourceShare on FushiSyncServer {
  /// 已装配且 host 开关开着的来源共享 host；否则是该回的拒绝。
  Future<({InterconnectSourceShareHost? host, shelf.Response? refused})>
  _sourceShareOpen() async {
    final InterconnectSourceShareHost? host = sourceShareHost;
    if (host == null) {
      return (
        host: null,
        refused: interconnectDenialResponse(InterconnectDenial.notAvailable),
      );
    }
    if (!await host.isSourceShareEnabled()) {
      return (host: null, refused: _sourceShareError(403, 'disabled'));
    }
    return (host: host, refused: null);
  }

  /// GET [kInterconnectSourceSharePath]：共享目录。
  Future<shelf.Response> _handleSourceShareCatalog() async {
    final (:InterconnectSourceShareHost? host, :shelf.Response? refused) =
        await _sourceShareOpen();
    if (host == null) return refused!;
    final InterconnectSourceShareCatalog catalog = await host
        .sourceShareCatalog();
    return shelf.Response.ok(
      jsonEncode(catalog.toJson()),
      headers: const <String, String>{
        'Content-Type': 'application/json; charset=utf-8',
        'Cache-Control': 'no-store',
      },
    );
  }

  /// GET [kInterconnectSourceSharePackagePath]`?kind=&id=`：一个插件包。
  Future<shelf.Response> _handleSourceSharePackage(
    shelf.Request request,
  ) async {
    final (:InterconnectSourceShareHost? host, :shelf.Response? refused) =
        await _sourceShareOpen();
    if (host == null) return refused!;
    final String? kind = request.url.queryParameters['kind'];
    final String? id = request.url.queryParameters['id'];
    if (kind == null || kind.isEmpty || id == null || id.isEmpty) {
      return _sourceShareError(400, 'bad_request');
    }
    final Uint8List? zip = await host.sourceSharePackage(kind, id);
    if (zip == null) return _sourceShareError(404, 'not_shared');
    return shelf.Response.ok(
      zip,
      headers: <String, String>{
        'Content-Type': 'application/zip',
        'Content-Length': '${zip.length}',
        'Cache-Control': 'no-store',
      },
    );
  }
}

shelf.Response _sourceShareError(int status, String code) => shelf.Response(
  status,
  body: jsonEncode(<String, String>{'error': code}),
  headers: const <String, String>{
    'content-type': 'application/json',
    'Cache-Control': 'no-store',
  },
);
