/// 宿主后台任务的操作实现（架构重构 C3「跨宿主能力只写一份」）：服务端 admin
/// （`/api/admin/jobs`）与互联 host（`/api/jobs`）挂的是这同一份实现。
///
/// 声明在 `packages/fushi_cli/lib/src/ops/specs/host_job_ops.dart`（[HostJobOps]），这里
/// 按声明 `bind`，宿主只注入任务管理器（[HostJobOpHost]）：
///
/// - 服务端：`packages/fushi_server/lib/src/admin/admin_api.dart` 登记进 admin 路由表，服务端
///   AI 助手的操作目录（`admin_ops.dart`）带同一批操作；
/// - 互联 host：`host_job_routes.dart` 的模块挂整套协议，外加只有它有的上传 / 取产物原始
///   端点（[buildHostJobRawRoutes]）。
///
/// 两个面同一套语义（以前各写一份时分叉过：admin 删一个不存在的任务回 500、没有任务
/// 管理器时静默回 ok；互联拒 `..` 而 admin 不拒）：
/// - 每次请求先做一次过期清理（[HostJobManager.housekeep]：读盘 + 按 TTL 回收）；
/// - 任务 id 一律过 [_id]（空、`..`、`/` 都 400）；
/// - 错误统一成 [CtlFailure]：任务不存在 404 `not_found`，状态冲突 409 `conflict`（消息是
///   冲突原因），参数错误 400 `bad_request`，host 没有任务能力 404 `not_found`（列表回
///   空表）；各宿主按自己的错误体编码。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/host_jobs/host_input_matcher.dart';
import 'package:fushi_engine/sync/host_jobs/host_job.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_manager.dart';
import 'package:shelf/shelf.dart' as shelf;

/// 宿主注入的依赖。
class HostJobOpHost {
  const HostJobOpHost({required this.jobs});

  /// 现取任务管理器；null = 这台机器此刻没有任务能力。
  final HostJobManager? Function() jobs;
}

/// 按 [mount] 这一面声明的操作逐条 `bind`（[HostJobOpMount.kinds] 的顺序）。
List<FushiOp> buildHostJobOps(HostJobOpMount mount, HostJobOpHost opHost) {
  final _HostJobOps impl = _HostJobOps(opHost);
  return <FushiOp>[
    for (final HostJobOpKind kind in mount.kinds)
      switch (kind) {
        HostJobOpKind.list => mount.list.bind(
          handler: (OpArgs args) => impl.list(),
        ),
        HostJobOpKind.create => mount.create!.bind(
          handler: impl.create,
          undo: impl.createUndo,
        ),
        HostJobOpKind.get => mount.getOne!.bind(
          handler: (OpArgs args) => impl.get(_id(args)),
        ),
        HostJobOpKind.match => mount.match!.bind(handler: impl.match),
        HostJobOpKind.start => mount.start!.bind(
          handler: (OpArgs args) => impl.start(_id(args)),
        ),
        HostJobOpKind.delete => mount.delete.bind(
          handler: (OpArgs args) => impl.delete(_id(args)),
          gates: <OpParam, OpGateRule>{
            HostJobOps.confirm: OpGateRule(
              modelOnly: true,
              refusal: () => const CtlFailure.rejected('confirmation_required'),
            ),
          },
        ),
      },
  ];
}

/// 只有互联面有的原始端点（上传输入、取产物）：同一个任务管理器、同一份 id 判据与错误
/// 映射（[CtlFailure] 交给宿主的 presenter 编码）。
List<CtlRoute> buildHostJobRawRoutes(HostJobOpHost opHost) {
  final _HostJobOps impl = _HostJobOps(opHost);
  return <CtlRoute>[
    HostJobOps.input.bindRaw(impl.putInput),
    HostJobOps.result.bindRaw(impl.result),
    HostJobOps.resultNamed.bindRaw(impl.result),
  ];
}

/// 任务 id 的唯一判据：不能为空、不能带 `..` 或 `/`（id 会拼进任务目录）。
String _validId(String id) {
  if (id.trim().isEmpty || id.contains('..') || id.contains('/')) {
    throw CtlFailure.badRequest('bad job id: $id');
  }
  return id;
}

String _id(OpArgs args) => _validId(args.requiredText(HostJobOps.id));

/// 任务管理器抛的类型化错误 → [CtlFailure]（两个宿主同一份映射）。
Future<T> _guard<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on HostJobNotFound {
    throw const CtlFailure(404, 'not_found', 'No such job');
  } on HostJobConflict catch (e) {
    throw CtlFailure.conflict(e.reason);
  } on FormatException catch (e) {
    throw CtlFailure.badRequest(e.message);
  } on ArgumentError catch (e) {
    throw CtlFailure.badRequest('${e.message}');
  }
}

class _HostJobOps {
  _HostJobOps(this._opHost);

  final HostJobOpHost _opHost;

  /// 现取任务管理器并先做一次过期清理；没有任务能力 404。
  Future<HostJobManager> _jobs() async {
    final HostJobManager jobs =
        _opHost.jobs() ??
        (throw const CtlFailure(404, 'not_found', 'jobs not available'));
    await jobs.housekeep();
    return jobs;
  }

  Future<Map<String, Object?>> list() => _guard(() async {
    final HostJobManager? jobs = _opHost.jobs();
    if (jobs == null) return const <String, Object?>{'jobs': <Object?>[]};
    await jobs.housekeep();
    return <String, Object?>{
      'jobs': <Map<String, Object?>>[
        for (final HostJobRecord r in jobs.list()) r.toWireJson(),
      ],
    };
  });

  Future<Map<String, Object?>> create(OpArgs args) => _guard(() async {
    final HostJobRecord rec = await (await _jobs()).create(
      args.requiredText(HostJobOps.kind),
      args.object(HostJobOps.params) ?? <String, Object?>{},
    );
    return <String, Object?>{'jobId': rec.id, ...rec.toWireJson()};
  });

  /// 仅撤销原始、未使用的任务。
  late final OpUndo createUndo = OpUndo(
    ownedFields: const <String>{'jobId'},
    record: (OpArgs args, Map<String, Object?> before, Object? result) =>
        OpUndoRecord(
          payload: <String, Object?>{
            'id': result is Map ? result['jobId'] : null,
            'createdAt': result is Map ? result['createdAt'] : null,
          },
          after: args.requiredText(HostJobOps.kind),
        ),
    restore: ConditionalRestore((
      Map<String, Object?> payload,
      Set<String> fields,
    ) async {
      final Object? id = payload['id'];
      final HostJobManager? jobs = _opHost.jobs();
      if (!fields.contains('jobId') ||
          id is! String ||
          jobs == null ||
          !await jobs.deleteIfUnused(
            id,
            createdAt: payload['createdAt'] as int?,
          )) {
        return const OpUndoOutcome.superseded('job already deleted or in use');
      }
      return const OpUndoOutcome.done();
    }),
  );

  Future<Map<String, Object?>> get(String id) =>
      _guard(() async => (await _jobs()).get(id).toWireJson());

  Future<Map<String, Object?>> match(OpArgs args) => _guard(() async {
    final String id = _id(args);
    final List<HostInputWanted> wanted = <HostInputWanted>[
      for (final Map<String, Object?> e in args.objects(HostJobOps.files)!)
        HostInputWanted.fromJson(e),
    ];
    final HostJobManager jobs = await _jobs();
    final ({List<String> matched, bool pending}) result = await jobs
        .matchInputs(id, wanted);
    return <String, Object?>{
      'matched': result.matched,
      'pending': result.pending,
      ...jobs.get(id).toWireJson(),
    };
  });

  Future<Map<String, Object?>> start(String id) => _guard(() async {
    final HostJobManager jobs = await _jobs();
    await jobs.start(id);
    return jobs.get(id).toWireJson();
  });

  Future<Map<String, Object?>> delete(String id) => _guard(() async {
    await (await _jobs()).delete(id);
    return const <String, Object?>{'ok': true};
  });

  Future<shelf.Response> putInput(
    shelf.Request request,
    Map<String, String> params,
  ) => _guard(() async {
    final String id = _validId(params['id']!);
    final HostJobManager jobs = await _jobs();
    await jobs.putInput(id, params['name']!, request.read());
    return _json(jobs.get(id).toWireJson());
  });

  /// `GET` / `HEAD`：主产物或具名产物。任务没完成回 409 `{reason: not_done, state}`。
  Future<shelf.Response> result(
    shelf.Request request,
    Map<String, String> params,
  ) => _guard(() async {
    final String method = request.method.toUpperCase();
    if (method != 'GET' && method != 'HEAD') return shelf.Response(405);
    final String id = _validId(params['id']!);
    final HostJobManager jobs = await _jobs();
    final HostJobRecord rec = jobs.get(id);
    if (rec.state != HostJobState.done) {
      return _json(<String, Object?>{
        'reason': 'not_done',
        'state': rec.state.name,
      }, status: 409);
    }
    final String? name = params['name'];
    final File? file = jobs.result(id, name);
    if (file == null || !await file.exists()) {
      throw const CtlFailure(404, 'not_found', 'No such output');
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
  });
}

shelf.Response _json(Map<String, Object?> body, {int status = 200}) =>
    shelf.Response(
      status,
      body: jsonEncode(body),
      headers: const <String, String>{'Content-Type': 'application/json'},
    );
