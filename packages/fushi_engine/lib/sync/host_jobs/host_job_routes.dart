/// `/api/jobs` 的 shelf 路由（鉴权由 FushiSyncServer 的 middleware 统一做，
/// 这里不豁免任何端点）。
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
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/sync/host_jobs/host_input_matcher.dart';
import 'package:fushi_engine/sync/host_jobs/host_job.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_manager.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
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

shelf.Response _json(Object body, {int status = 200}) => shelf.Response(
  status,
  body: jsonEncode(body),
  headers: const <String, String>{'Content-Type': 'application/json'},
);

Future<shelf.Response> handleHostJobRequest(
  HostJobManager jobs,
  shelf.Request request,
  String method,
  String reqPath,
) async {
  await jobs.housekeep();
  final List<String> seg = reqPath
      .substring('/api/jobs'.length)
      .split('/')
      .where((String s) => s.isNotEmpty)
      .map(Uri.decodeComponent)
      .toList(growable: false);
  try {
    if (seg.isEmpty) {
      if (method == 'GET') {
        return _json(<String, Object?>{
          'jobs': jobs.list().map((HostJobRecord r) => r.toWireJson()).toList(),
        });
      }
      if (method == 'POST') {
        final Object? decoded = jsonDecode(
          await readBoundedBodyString(
            request,
            maxBytes: kHostJobCreateBodyMaxBytes,
          ),
        );
        if (decoded is! Map) {
          return shelf.Response(400, body: 'JSON object body required');
        }
        final String? kind = decoded['kind']?.toString();
        if (kind == null || kind.isEmpty) {
          return shelf.Response(400, body: 'Missing kind');
        }
        final Object? rawParams = decoded['params'];
        final Map<String, Object?> params = rawParams is Map
            ? Map<String, Object?>.from(rawParams)
            : <String, Object?>{};
        final HostJobRecord rec = await jobs.create(kind, params);
        return _json(<String, Object?>{'jobId': rec.id, ...rec.toWireJson()});
      }
      return shelf.Response(405);
    }
    final String id = seg.first;
    if (id.contains('..') || id.contains('/')) return shelf.Response(400);
    if (seg.length == 1) {
      if (method == 'GET') return _json(jobs.get(id).toWireJson());
      if (method == 'DELETE') {
        await jobs.delete(id);
        return _json(const <String, Object?>{'ok': true});
      }
      return shelf.Response(405);
    }
    final String action = seg[1];
    if (action == 'input' && seg.length == 3) {
      if (method != 'PUT') return shelf.Response(405);
      await jobs.putInput(id, seg[2], request.read());
      return _json(jobs.get(id).toWireJson());
    }
    if (action == 'inputs' && seg.length == 3 && seg[2] == 'match') {
      if (method != 'POST') return shelf.Response(405);
      final Object? decoded = jsonDecode(
        await readBoundedBodyString(
          request,
          maxBytes: kHostJobMatchBodyMaxBytes,
        ),
      );
      if (decoded is! Map || decoded['files'] is! List) {
        return shelf.Response(400, body: 'JSON {files: [...]} required');
      }
      final List<HostInputWanted> wanted = <HostInputWanted>[
        for (final Object? e in decoded['files'] as List)
          HostInputWanted.fromJson(e),
      ];
      final ({List<String> matched, bool pending}) result = await jobs
          .matchInputs(id, wanted);
      return _json(<String, Object?>{
        'matched': result.matched,
        'pending': result.pending,
        ...jobs.get(id).toWireJson(),
      });
    }
    if (action == 'start' && seg.length == 2) {
      if (method != 'POST') return shelf.Response(405);
      await jobs.start(id);
      return _json(jobs.get(id).toWireJson());
    }
    if (action == 'result') {
      if (method != 'GET' && method != 'HEAD') return shelf.Response(405);
      final HostJobRecord rec = jobs.get(id);
      if (rec.state != HostJobState.done) {
        return _json(<String, Object?>{
          'reason': 'not_done',
          'state': rec.state.name,
        }, status: 409);
      }
      final String? name = seg.length >= 3 ? seg[2] : null;
      final File? file = jobs.result(id, name);
      if (file == null || !await file.exists()) {
        return shelf.Response.notFound('No such output');
      }
      final int length = await file.length();
      return shelf.Response.ok(
        method == 'HEAD' ? null : file.openRead(),
        headers: <String, String>{
          'Content-Type': jobs.contentTypeFor(
            id,
            name ?? rec.primaryOutput ?? '',
          ),
          'Content-Length': '$length',
        },
      );
    }
    return shelf.Response.notFound('Unknown jobs route');
  } on HostJobNotFound {
    return shelf.Response.notFound('No such job');
  } on HostJobConflict catch (e) {
    return _json(<String, Object?>{'reason': e.reason}, status: 409);
  } on FormatException catch (e) {
    return shelf.Response(400, body: e.message);
  }
}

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

  Future<shelf.Response> handle(
    InterconnectRequest request,
    InterconnectCaller caller,
    HostJobManager j,
  ) async {
    return handleHostJobRequest(
      j,
      request.raw,
      request.method.toUpperCase(),
      request.path,
    );
  }

  @override
  Future<void> dispose() async => jobs?.disposeAll();
}
