/// 互联 host 的「通用任务协议」模块（`/api/jobs*` + 能力位 `jobs`，设计 §3.4）。鉴权由
/// FushiSyncServer 的端点表统一做，这里不豁免任何端点。
///
/// 路由不在这里写：JSON 端点挂的是 [buildHostJobOps] 按 [HostJobOpMount.interconnect]
/// 声明绑出来的同一份实现（服务端 admin 的 `/api/admin/jobs` 也挂它，见
/// `host_job_ops.dart`），上传 / 取产物是同一份实现里只有互联面有的原始端点
/// （[buildHostJobRawRoutes]）。这里只放互联这一面的线上形状
/// （[_InterconnectHostJobPresenter]）。
///
/// ```
/// GET    /api/jobs                        列表
/// POST   /api/jobs                        {kind, params} → {jobId, state}
/// GET    /api/jobs/<id>                   轮询
/// POST   /api/jobs/<id>/inputs/match      {files:[{name,sha256,size}]} → {matched:[name], pending}
///                                         host 本地有同内容文件的那几份不必上传
///                                         只查哈希缓存、不在请求里读文件；pending =
///                                         host 还在后台算冷文件哈希，客户端稍后再问
/// PUT    /api/jobs/<id>/input/<name>      上传输入（body=bytes）
/// POST   /api/jobs/<id>/start
/// GET    /api/jobs/<id>/result[/<name>]   产物
/// DELETE /api/jobs/<id>                   取消 + 清理
/// ```
///
/// 错误体沿用这条路由一直以来的形状（老客户端把非 2xx 的正文原样显示）：冲突 409 是
/// JSON `{reason, code, message}`，其余是纯文本原因。
library;

import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_manager.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_ops.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/interconnect_op_dispatcher.dart';
import 'package:fushi_engine/sync/remote_lookup_routes.dart'
    show readBoundedBodyString;
import 'package:shelf/shelf.dart' as shelf;

/// `POST /api/jobs` 建任务的请求体上限：只有 kind + 一小份 params（输入文件另走
/// `input` 上传），64 KiB 足够。超限抛 BodyTooLargeException，由 host pipeline 回 413。
const int kHostJobCreateBodyMaxBytes = 64 * 1024;

/// `POST /api/jobs/<id>/inputs/match` 的请求体上限：每个输入一条
/// `{name, sha256, size}`（约 150–300 字节），1 MiB 容得下数千个文件的有声书 /
/// 合集；超限时 client 把这步当可选失败、退回逐个上传。
const int kHostJobMatchBodyMaxBytes = 1024 * 1024;

/// 通用任务协议（ASR 等，设计 §3.4）的互联模块（`/api/jobs*` + 能力位 `jobs`）。[jobs] 为 null =
/// host 不提供：端点 404、能力位无 `jobs`。
class HostJobsInterconnectModule extends InterconnectHostModule {
  HostJobsInterconnectModule(this.jobs);

  final HostJobManager? jobs;

  @override
  String get name => 'jobs';

  @override
  List<InterconnectCapability> get capabilities => <InterconnectCapability>[
    InterconnectCapability('jobs', capability),
  ];

  /// 能力值；null = 本 host 此刻不提供（键不出现）。
  Future<Object?> capability() async => jobs?.capability();

  @override
  List<InterconnectRoute<Object?>> get routes => <InterconnectRoute<Object?>>[
    InterconnectRoute.on<InterconnectCaller, HostJobManager>(
      const InterconnectPath.subtree('/api/jobs'),
      feature: feature,
      gate: InterconnectGate.credential(),
      handler: handle,
    ),
  ];

  /// 「装没装」只在这里声明一遍：没装由端点表回 404，[handle] 收到的功能对象恒非空。
  late final InterconnectFeature<HostJobManager> feature =
      InterconnectFeature<HostJobManager>('jobs', () => jobs);

  late final List<CtlRoute> _routes = <CtlRoute>[
    for (final FushiOp op in buildHostJobOps(
      HostJobOpMount.interconnect,
      HostJobOpHost(jobs: () => jobs),
    ))
      op.route,
    ...buildHostJobRawRoutes(HostJobOpHost(jobs: () => jobs)),
  ];

  late final CtlShelfDispatcher _dispatcher = interconnectOpDispatcher(
    routes: () => _routes,
    presenter: const _InterconnectHostJobPresenter(),
  );

  Future<shelf.Response> handle(
    InterconnectRequest request,
    InterconnectCaller caller,
    HostJobManager j,
  ) => dispatch(request.raw);

  /// 按请求的完整路径分发到任务路由（门已在端点表过完）。
  Future<shelf.Response> dispatch(shelf.Request request) =>
      _dispatcher.handle(request, path: request.requestedUri.path);

  @override
  Future<void> dispose() async => jobs?.disposeAll();
}

shelf.Response _json(Object body, {int status = 200}) => shelf.Response(
  status,
  body: jsonEncode(body),
  headers: const <String, String>{'Content-Type': 'application/json'},
);

/// 互联这一面的线上形状（见库文档）。
class _InterconnectHostJobPresenter extends CtlShelfPresenter {
  const _InterconnectHostJobPresenter();

  @override
  Future<Map<String, Object?>> readBody(
    shelf.Request request,
    CtlRoute route,
    Map<String, String> params,
  ) async {
    if (route.method != 'POST') return <String, Object?>{};
    final String text = await readBoundedBodyString(
      request,
      maxBytes: route.pattern == InterconnectHostJobOps.match.pattern
          ? kHostJobMatchBodyMaxBytes
          : kHostJobCreateBodyMaxBytes,
    );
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
      'reason': f.message ?? f.code,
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
      : shelf.Response.notFound('Unknown jobs route');

  @override
  shelf.Response notReady(CtlRoute route) =>
      _json(const <String, Object?>{'reason': 'not_ready'}, status: 409);
}
