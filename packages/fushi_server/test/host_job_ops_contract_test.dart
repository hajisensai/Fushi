import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/host_jobs/host_job.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_manager.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_ops.dart';
import 'package:fushi_engine/sync/host_jobs/host_job_runner.dart';
import 'package:fushi_server/src/admin/admin_wire.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import '../../fushi_engine/test/support/host_test_assembly.dart';
import 'support/poll_until.dart';

/// 宿主任务能力的两个宿主（服务端 admin `/api/admin/jobs`、互联 host `/api/jobs`）挂的是
/// 同一份实现（engine `host_job_ops.dart`，架构重构 C3）。同一个任务管理器、同一组用例从
/// 两个宿主各自真实的 HTTP 入口打进去（互联走 [FushiSyncServer] 的整条请求管线）：
/// 状态码与回包必须一致——以前两份手写外壳分叉过（admin 删不存在的任务回 500、没有任务
/// 管理器时静默回 ok；互联拒 `..` 而 admin 不拒）。
class _EchoRunner implements HostJobRunner {
  @override
  String get kind => 'echo';

  @override
  Future<Map<String, Object?>> capability() async => <String, Object?>{
    'ready': true,
  };

  @override
  void validateParams(Map<String, Object?> params) {}

  @override
  String contentTypeFor(String outputName) => 'text/plain; charset=utf-8';

  @override
  Future<HostJobOutcome> run(HostJobContext ctx) async =>
      const HostJobOutcome(outputs: <String, String>{});
}

typedef _Reply = ({int status, String text});

class _Surface {
  _Surface(this.name, this.root, this.send);

  final String name;
  final String root;
  final Future<_Reply> Function(String method, String path, {Object? body})
  send;
}

Future<_Reply> _shelf(
  Future<shelf.Response> Function(shelf.Request) handler,
  String method,
  String path, {
  Object? body,
  String? authorization,
}) async {
  final shelf.Response r = await handler(
    shelf.Request(
      method,
      Uri.parse('http://127.0.0.1$path'),
      body: body == null ? null : jsonEncode(body),
      headers: <String, String>{
        'content-type': 'application/json',
        'authorization': ?authorization,
      },
    ),
  );
  return (status: r.statusCode, text: await r.readAsString());
}

/// 记下每个任务是在谁的上下文里跑的；第一个任务等 [gate] 放行，让后面的排队。
class _OriginRunner extends _EchoRunner {
  final Completer<void> gate = Completer<void>();
  final List<CtlCallOrigin?> origins = <CtlCallOrigin?>[];

  @override
  Future<HostJobOutcome> run(HostJobContext ctx) async {
    origins.add(AiCallContext.current?.origin);
    await gate.future;
    return const HostJobOutcome(outputs: <String, String>{});
  }
}

void main() {
  late Directory tmp;
  late HostJobManager jobs;
  late List<_Surface> surfaces;
  HostJobManager? installed;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi-job-contract-');
    jobs = HostJobManager(
      jobRoot: Directory('${tmp.path}/jobs'),
      runners: <HostJobRunner>[_EchoRunner()],
    );
    installed = jobs;
    const String token = 'contract-token';
    final FushiSyncServer interconnect = partialSyncServer(
      syncDataDir: tmp.path,
      port: 0,
      token: token,
      hostJobs: jobs,
    );
    final String credential =
        'Basic ${base64Encode(utf8.encode('peer:$token'))}';
    final AdminRouteTable admin =
        AdminRouteTable(
          onError:
              (Object error, StackTrace stack, String method, String path) =>
                  Error.throwWithStackTrace(error, stack),
        )..engineOps(
          buildHostJobOps(
            HostJobOpMount.server,
            HostJobOpHost(jobs: () => installed),
          ),
        );
    surfaces = <_Surface>[
      _Surface(
        'interconnect',
        HostJobOps.interconnectRoot,
        (String method, String path, {Object? body}) => _shelf(
          interconnect.handleInProcess,
          method,
          path,
          body: body,
          authorization: credential,
        ),
      ),
      _Surface(
        'admin',
        HostJobOps.adminRoot,
        (String method, String path, {Object? body}) =>
            _shelf(admin.handle, method, path, body: body),
      ),
    ];
  });

  tearDown(() async {
    await jobs.whenIdle();
    await tmp.delete(recursive: true);
  });

  Future<String> createJob() async {
    final HostJobRecord rec = await jobs.create('echo', <String, Object?>{});
    return rec.id;
  }

  test('撤销新建任务不能删除正在上传或已经收到过输入的任务', () async {
    final String id = (await jobs.create('echo', <String, Object?>{})).id;
    final StreamController<List<int>> input = StreamController<List<int>>();
    final Future<void> uploading = jobs.putInput(id, 'input', input.stream);
    final OpUndo undo = buildHostJobOps(
      HostJobOpMount.interconnect,
      HostJobOpHost(jobs: () => jobs),
    ).singleWhere((FushiOp op) => op.undo != null).undo!;
    Future<OpUndoStatus> revert(String job) async =>
        (await undo.revert(<String, Object?>{'id': job})).status;
    expect(await revert(id), OpUndoStatus.superseded);
    input.add(<int>[1]);
    await input.close();
    await uploading;
    expect(await revert(id), OpUndoStatus.superseded);
    expect(jobs.get(id).inputs, contains('input'));
    final String unused = (await jobs.create('echo', <String, Object?>{})).id;
    expect(
      await Future.wait(<Future<OpUndoStatus>>[revert(unused), revert(unused)]),
      unorderedEquals(<OpUndoStatus>[
        OpUndoStatus.done,
        OpUndoStatus.superseded,
      ]),
    );
  });

  test('列表：两个面同一个形状 {jobs: [任务行]}', () async {
    final String id = await createJob();
    for (final _Surface s in surfaces) {
      final _Reply r = await s.send('GET', s.root);
      expect(r.status, 200, reason: s.name);
      final List<Object?> rows =
          (jsonDecode(r.text) as Map<String, Object?>)['jobs']!
              as List<Object?>;
      expect(rows, hasLength(1), reason: s.name);
      expect((rows.single! as Map<String, Object?>)['id'], id, reason: s.name);
    }
  });

  test('删除：存在 → {ok}；不存在 → 404（admin 以前回 500）；id 带 .. → 400', () async {
    for (final _Surface s in surfaces) {
      final String id = await createJob();
      _Reply r = await s.send('DELETE', '${s.root}/$id');
      expect(r.status, 200, reason: s.name);
      expect(jsonDecode(r.text), <String, Object?>{'ok': true}, reason: s.name);
      expect(jobs.list().where((HostJobRecord j) => j.id == id), isEmpty);
      r = await s.send('DELETE', '${s.root}/$id');
      expect(r.status, 404, reason: '${s.name} ${r.text}');
      r = await s.send('DELETE', '${s.root}/a..b');
      expect(r.status, 400, reason: '${s.name} ${r.text}');
    }
  });

  test('admin：这台机器没有任务能力 → 列表空表、删除 404（以前静默回 ok）', () async {
    installed = null;
    final _Surface admin = surfaces.last;
    _Reply r = await admin.send('GET', admin.root);
    expect(r.status, 200);
    expect(jsonDecode(r.text), <String, Object?>{'jobs': <Object?>[]});
    r = await admin.send('DELETE', '${admin.root}/x');
    expect(r.status, 404);
    expect((jsonDecode(r.text) as Map<String, Object?>)['reason'], 'not_found');
  });

  test('互联：错误体沿用纯文本 / 冲突 JSON；新版客户端多带的字段忽略', () async {
    final _Surface interconnect = surfaces.first;
    _Reply r = await interconnect.send(
      'POST',
      HostJobOps.interconnectRoot,
      body: <String, Object?>{
        'kind': 'echo',
        'params': <String, Object?>{},
        'extraFutureField': true,
      },
    );
    expect(r.status, 200, reason: r.text);
    final String id =
        (jsonDecode(r.text) as Map<String, Object?>)['jobId']! as String;
    r = await interconnect.send('GET', '${HostJobOps.interconnectRoot}/nope');
    expect((r.status, r.text), (404, 'No such job'));
    r = await interconnect.send(
      'POST',
      '${HostJobOps.interconnectRoot}/$id/start',
    );
    expect(r.status, 200, reason: r.text);
    await jobs.whenIdle();
    r = await interconnect.send(
      'POST',
      '${HostJobOps.interconnectRoot}/$id/start',
    );
    expect(r.status, 409, reason: r.text);
    final Map<String, Object?> conflict =
        jsonDecode(r.text) as Map<String, Object?>;
    expect(conflict['reason'], isA<String>());
    expect(conflict['code'], 'conflict');
    r = await interconnect.send(
      'PATCH',
      '${HostJobOps.interconnectRoot}/$id/start',
    );
    expect(r.status, 405);
  });

  test('两个面都挂的操作：参数对象、方法、风险、说明是同一份', () {
    for (final HostJobOpKind kind in HostJobOpMount.server.kinds) {
      final OpSpec a = HostJobOpMount.server[kind]!;
      final OpSpec b = HostJobOpMount.interconnect[kind]!;
      expect(b.method, a.method, reason: '$kind');
      expect(b.risk, a.risk, reason: '$kind');
      expect(b.summary, a.summary, reason: '$kind');
      expect(
        b.pattern.substring(HostJobOps.interconnectRoot.length),
        a.pattern.substring(HostJobOps.adminRoot.length),
        reason: '$kind',
      );
      expect(b.params.length, a.params.length, reason: '$kind');
      for (int k = 0; k < a.params.length; k++) {
        expect(identical(a.params[k], b.params[k]), isTrue, reason: '$kind');
      }
    }
  });

  test('排队的任务各用自己启动者的 AI 选择，不串到第一个启动者头上', () async {
    final _OriginRunner runner = _OriginRunner();
    final HostJobManager queue = HostJobManager(
      jobRoot: Directory('${tmp.path}/queue'),
      runners: <HostJobRunner>[runner],
    );
    Future<void> start(CtlCallOrigin? origin) async {
      final HostJobRecord job = await queue.create('echo', <String, Object?>{});
      await AiCallContext.runIn(
        origin == null ? null : AiCallContext(origin: origin),
        () => queue.start(job.id),
      );
    }

    await start(CtlCallOrigin.cli);
    await start(null);
    await start(CtlCallOrigin.mcp);
    runner.gate.complete();
    await pollUntil(
      () => queue.list().every((HostJobRecord j) => j.isTerminal),
      reason: '三个任务都跑完',
    );
    await queue.whenIdle();
    expect(runner.origins, <CtlCallOrigin?>[
      CtlCallOrigin.cli,
      null,
      CtlCallOrigin.mcp,
    ]);
  });
}
