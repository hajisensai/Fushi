/// 互联 host 的「代下载」模块（`/api/downloads*` + 能力位 `downloads`，设计 §3.3）。
/// 鉴权由 FushiSyncServer 的端点表统一做。
///
/// 路由不在这里写：挂的是 [buildDownloadOps] 按 [DownloadOpMount.interconnect] 声明绑出来
/// 的同一份实现（app 控制通道与服务端 admin 也挂它，见 `download_ops.dart`），这里只放
/// 互联这一面的线上形状（[_InterconnectDownloadPresenter]）。
///
/// ```
/// GET    /api/downloads                  {supported, backend, kinds, jobs: [...]}
/// POST   /api/downloads                  {magnet | torrent, title?, mediaKind?, discoveryKind?,
///                                         files?, year?, metadataProvider?, externalId?,
///                                         subtitlePolicy?} → {jobId, title, …任务行}
///                                         （字段见 HostDownloadAddRequest）
/// GET    /api/downloads/<id>/subtitles   {subtitles: [...]}
/// POST   /api/downloads/<id>/cancel      {ok}
/// POST   /api/downloads/<id>/retry       {ok}
/// DELETE /api/downloads/<id>[?deleteFiles=true|false]   {ok, jobId, deletedFiles, undeletedFiles}
/// ```
///
/// `deleteFiles` 缺省 = 旧客户端，host 按各自的历史缺省处理（BUG-3437）。错误体沿用这条
/// 路由一直以来的形状（老客户端把非 2xx 的正文原样显示）：409 是 JSON
/// `{reason, code, message}`（`action_required` / `conflict`），其余是纯文本原因。
library;

import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/downloads/download_ops.dart';
import 'package:fushi_engine/sync/downloads/host_download_host.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/remote_lookup_routes.dart'
    show readBoundedBodyString;
import 'package:shelf/shelf.dart' as shelf;

shelf.Response _json(Object body, {int status = 200}) => shelf.Response(
  status,
  body: jsonEncode(body),
  headers: const <String, String>{'Content-Type': 'application/json'},
);

/// 代下载（设计 §3.3）的互联模块（`/api/downloads*` + 能力位 `downloads`）。[host] 为 null = host
/// 不提供：端点 404、能力位无 `downloads`。
class HostDownloadsInterconnectModule extends InterconnectHostModule {
  HostDownloadsInterconnectModule(this.host);

  final HostDownloadHost? host;

  @override
  String get name => 'downloads';

  @override
  List<InterconnectCapability> get capabilities => <InterconnectCapability>[
    InterconnectCapability('downloads', capability),
  ];

  /// 能力值；null = 本 host 此刻不提供（键不出现）。
  Future<Object?> capability() async {
    final Map<String, Object?>? downloads = await host?.capability();
    if (downloads == null) return null;
    // `deleteFilesParam`：本路由的 DELETE 认 `?deleteFiles=`（BUG-3437）；老 host 没有这个键，
    // client 据此决定能不能让用户选「同时删除已下载文件」。
    return <String, Object?>{
      ...downloads,
      kHostDownloadDeleteFilesParamCapability: true,
      'conditionalRestore': true,
    };
  }

  @override
  List<InterconnectRoute<Object?>> get routes => <InterconnectRoute<Object?>>[
    InterconnectRoute.on<InterconnectCaller, HostDownloadHost>(
      const InterconnectPath.subtree(DownloadOps.interconnectRoot),
      feature: feature,
      gate: InterconnectGate.credential(),
      handler: handle,
    ),
  ];

  /// 「装没装」只在这里声明一遍：没装由端点表回 404，[handle] 收到的功能对象恒非空。
  late final InterconnectFeature<HostDownloadHost> feature =
      InterconnectFeature<HostDownloadHost>('downloads', () => host);

  late final List<CtlRoute> _routes = <CtlRoute>[
    for (final FushiOp op in buildDownloadOps(
      DownloadOpMount.interconnect,
      DownloadOpHost.single(() => host),
    ))
      op.route,
  ];

  late final CtlShelfDispatcher _dispatcher = CtlShelfDispatcher(
    origin: CtlCallOrigin.app,
    routes: () => _routes,
    presenter: const _InterconnectDownloadPresenter(),
  );

  Future<shelf.Response> handle(
    InterconnectRequest request,
    InterconnectCaller caller,
    HostDownloadHost h,
  ) => dispatch(request.raw);

  /// 按请求的完整路径分发到下载路由（门已在端点表过完）。
  Future<shelf.Response> dispatch(shelf.Request request) =>
      _dispatcher.handle(request, path: request.requestedUri.path);
}

/// 互联这一面的线上形状（见库文档）。
class _InterconnectDownloadPresenter extends CtlShelfPresenter {
  const _InterconnectDownloadPresenter();

  @override
  Future<Map<String, Object?>> readBody(
    shelf.Request request,
    CtlRoute route,
    Map<String, String> params,
  ) async {
    if (route.method != 'POST') return <String, Object?>{};
    final String text = await readBoundedBodyString(request);
    if (text.trim().isEmpty) return <String, Object?>{};
    final Object? decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw const FormatException('JSON object body required');
    }
    return Map<String, Object?>.from(decoded);
  }

  @override
  shelf.Response reply(CtlRoute route, Object? result) =>
      _json(result ?? const <String, Object?>{'ok': true});

  @override
  shelf.Response failure(
    CtlRoute route,
    Object error,
    StackTrace stack,
    String method,
    String path,
  ) => switch (error) {
    CtlFailure(status: 409) && final CtlFailure f => _json(<String, Object?>{
      'reason': f.code,
      'code': f.code,
      'message': f.message ?? f.code,
    }, status: 409),
    final CtlFailure f => shelf.Response(f.status, body: f.message ?? f.code),
    final FormatException e => shelf.Response(400, body: e.message),
    // 其余（请求体超限等）照旧交给互联服务器的统一处理。
    _ => Error.throwWithStackTrace(error, stack),
  };

  @override
  shelf.Response unknownRoute(
    String method,
    String path, {
    required bool pathKnown,
  }) => pathKnown
      ? shelf.Response(405)
      : shelf.Response.notFound('Unknown downloads route');

  @override
  shelf.Response notReady(CtlRoute route) =>
      _json(const <String, Object?>{'reason': 'not_ready'}, status: 409);
}
