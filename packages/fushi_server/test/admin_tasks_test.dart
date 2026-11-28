import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_tasks.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/host_bindings.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';
import 'support/fake_rwkv.dart';

/// admin API 后台动作的任务身份：启动回包带 `taskId`，`GET /api/admin/tasks/<id>`
/// 读得到终态（成功 / 失败都有），同一动作同一对象不并发跑第二份。
void main() {
  group('AdminTasks（进程内任务表）', () {
    test('成功：running → succeeded，带摘要与结果', () async {
      int n = 0;
      final AdminTasks tasks = AdminTasks(newId: () => 't${++n}');
      final Completer<AdminTaskOutcome> gate = Completer<AdminTaskOutcome>();
      final ({AdminTask task, bool started}) r = tasks.start(
        AdminTaskKind.scan,
        run: () => gate.future,
      );
      expect(r.started, isTrue);
      expect(r.task.toJson(), containsPair('state', 'running'));
      expect(r.task.toJson().containsKey('finishedAt'), isFalse);
      expect(tasks.running(AdminTaskKind.scan), same(r.task));
      gate.complete(
        const AdminTaskOutcome(
          summary: 'videos +1',
          result: <String, Object?>{'errors': <String>[]},
        ),
      );
      await Future<void>.delayed(Duration.zero);
      final Map<String, Object?> json = tasks['t1']!.toJson();
      expect(json['taskId'], 't1');
      expect(json['kind'], 'scan');
      expect(json['state'], 'succeeded');
      expect(json['summary'], 'videos +1');
      expect(json['result'], <String, Object?>{'errors': <String>[]});
      expect(json.containsKey('finishedAt'), isTrue);
      expect(() => jsonEncode(json), returnsNormally);
      expect(tasks.running(AdminTaskKind.scan), isNull);
    });

    test(
      '失败有终态：抛异常 → failed + error，并交给 onError；没达到目的 → failed + 摘要',
      () async {
        final AdminTasks tasks = AdminTasks();
        final List<Object> logged = <Object>[];
        final AdminTask thrown = tasks
            .start(
              AdminTaskKind.modelPull,
              subject: 'ja',
              run: () async => throw StateError('disk full'),
              onError: (Object e, StackTrace _) => logged.add(e),
            )
            .task;
        // 同步抛的实现也一样进终态。
        final AdminTask thrownSync = tasks
            .start(
              AdminTaskKind.modelPull,
              subject: 'en',
              run: () => throw const FormatException('unknown language'),
            )
            .task;
        final AdminTask unmet = tasks
            .start(
              AdminTaskKind.scrapeAiIdentify,
              subject: 'w1',
              run: () async => const AdminTaskOutcome(
                succeeded: false,
                summary: 'not identified',
              ),
            )
            .task;
        await Future<void>.delayed(Duration.zero);
        expect(thrown.state, AdminTaskState.failed);
        expect(thrown.toJson()['error'], contains('disk full'));
        expect(thrown.toJson()['subject'], 'ja');
        expect(logged.single, isA<StateError>());
        expect(thrownSync.state, AdminTaskState.failed);
        expect(thrownSync.error, contains('unknown language'));
        expect(unmet.state, AdminTaskState.failed);
        expect(unmet.summary, 'not identified');
        expect(unmet.error, isNull);
      },
    );

    test('同一动作同一对象不并发跑第二份；对象不同各跑各的；跑完后可以再起', () async {
      final AdminTasks tasks = AdminTasks();
      int runs = 0;
      final Completer<AdminTaskOutcome> gate = Completer<AdminTaskOutcome>();
      Future<AdminTaskOutcome> run() {
        runs++;
        return gate.future;
      }

      final ({AdminTask task, bool started}) first = tasks.start(
        AdminTaskKind.modelPull,
        subject: 'ja',
        run: run,
      );
      final ({AdminTask task, bool started}) again = tasks.start(
        AdminTaskKind.modelPull,
        subject: 'ja',
        run: run,
      );
      expect(again.started, isFalse);
      expect(again.task, same(first.task));
      expect(runs, 1);
      final ({AdminTask task, bool started}) other = tasks.start(
        AdminTaskKind.modelPull,
        subject: 'en',
        run: run,
      );
      expect(other.started, isTrue);
      expect(other.task.id, isNot(first.task.id));
      expect(tasks.anyRunning(AdminTaskKind.modelPull), isTrue);
      expect(tasks.anyRunning(AdminTaskKind.scan), isFalse);
      gate.complete(const AdminTaskOutcome());
      await Future<void>.delayed(Duration.zero);
      expect(tasks.anyRunning(AdminTaskKind.modelPull), isFalse);
      final ({AdminTask task, bool started}) later = tasks.start(
        AdminTaskKind.modelPull,
        subject: 'ja',
        run: () async => const AdminTaskOutcome(),
      );
      expect(later.started, isTrue);
      expect(later.task.id, isNot(first.task.id));
      // 新的在前。
      expect(tasks.list().first, same(later.task));
    });

    test('结束的任务只留最近 keepFinished 条；在跑的不清', () async {
      int n = 0;
      final AdminTasks tasks = AdminTasks(
        keepFinished: 2,
        newId: () => 't${++n}',
      );
      final Completer<AdminTaskOutcome> never = Completer<AdminTaskOutcome>();
      tasks.start(AdminTaskKind.scan, run: () => never.future);
      for (int i = 0; i < 4; i++) {
        tasks.start(
          AdminTaskKind.modelPull,
          subject: 'm$i',
          run: () async => const AdminTaskOutcome(),
        );
        await Future<void>.delayed(Duration.zero);
      }
      expect(tasks.list().map((AdminTask t) => t.id), <String>[
        't5',
        't4',
        't1',
      ]);
      expect(tasks['t1']!.state, AdminTaskState.running);
    });
  });

  group('admin API', () {
    late Directory tmp;
    late FushiDatabase db;
    late File configFile;
    HeadlessHost? startedHost;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('fushi_admin_tasks_');
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      configFile = File(p.join(tmp.path, 'fushi_server.yaml'));
    });

    tearDown(() async {
      await startedHost?.stop();
      startedHost = null;
      await db.close();
      engineLog = const StderrEngineLogSink();
      enginePaths = const UninstalledEnginePaths();
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    });

    Future<AdminApi> build({bool startHost = false}) async {
      final ServerConfig config = ServerConfig.defaults(
        dataDir: p.join(tmp.path, 'data'),
      ).copyWith(adminToken: 'tok', port: 0, bind: '127.0.0.1', tls: false);
      await config.save(configFile);
      final ServerPaths paths = ServerPaths(config.dataDir);
      await paths.ensureLayout();
      final ServerLog log = ServerLog(file: File(p.join(tmp.path, 'srv.log')));
      installServerHostBindings(config: config, paths: paths, log: log);
      final ServerPrefs prefs = ServerPrefs(db);
      final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
      final HeadlessHost host = HeadlessHost(
        srsRwkvHttpClient: noNetworkHttpClient,
        config: config,
        paths: paths,
        db: db,
        prefs: prefs,
        identity: identity,
        p2pAvailable: () => false,
      );
      if (startHost) {
        await host.start();
        startedHost = host;
      }
      return AdminApi(
        AdminContext(
          config: config,
          configFile: configFile,
          paths: paths,
          log: log,
          db: db,
          identity: identity,
          host: host,
          startedAt: DateTime.now(),
        ),
      );
    }

    Future<({int status, Map<String, dynamic> json})> call(
      AdminApi api,
      String method,
      String path, [
      Map<String, Object?>? body,
    ]) async {
      final shelf.Response r = await api.handle(
        shelf.Request(
          method,
          Uri.parse('http://localhost$path'),
          body: body == null ? null : jsonEncode(body),
        ),
      );
      return (
        status: r.statusCode,
        json: Map<String, dynamic>.from(
          jsonDecode(await r.readAsString())! as Map,
        ),
      );
    }

    Future<Map<String, dynamic>> settled(AdminApi api, String taskId) async {
      for (int i = 0; i < 400; i++) {
        final ({int status, Map<String, dynamic> json}) r = await call(
          api,
          'GET',
          '/api/admin/tasks/$taskId',
        );
        expect(r.status, 200);
        if (r.json['state'] != 'running') return r.json;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      fail('任务 $taskId 一直没结束');
    }

    test('扫描：回包带 taskId，按它读到终态；列表里有；没有的 id 404', () async {
      final AdminApi api = await build();
      final ({int status, Map<String, dynamic> json}) started = await call(
        api,
        'POST',
        '/api/admin/scan',
        <String, Object?>{},
      );
      expect(started.status, 200);
      expect(started.json['started'], isTrue);
      expect(started.json['scanning'], isTrue);
      final String taskId = started.json['taskId'] as String;
      expect(taskId, isNotEmpty);

      final Map<String, dynamic> done = await settled(api, taskId);
      expect(done['taskId'], taskId);
      expect(done['kind'], AdminTaskKind.scan);
      expect(done['state'], 'succeeded');
      expect(done['summary'], contains('errors 0'));
      expect(done['finishedAt'], isNotNull);

      final ({int status, Map<String, dynamic> json}) listed = await call(
        api,
        'GET',
        '/api/admin/tasks',
      );
      expect((listed.json['tasks'] as List).single, done);

      final ({int status, Map<String, dynamic> json}) missing = await call(
        api,
        'GET',
        '/api/admin/tasks/nope',
      );
      expect(missing.status, 404);
      expect(missing.json['error'], contains('nope'));
    });

    test('拉模型失败有终态：认不出的语言 → failed + error；跑完不再算在拉', () async {
      final AdminApi api = await build();
      final ({int status, Map<String, dynamic> json}) started = await call(
        api,
        'POST',
        '/api/admin/models/pull',
        <String, Object?>{'model': 'no-such-language'},
      );
      expect(started.status, 200);
      expect(started.json['pulling'], isTrue);
      final Map<String, dynamic> done = await settled(
        api,
        started.json['taskId'] as String,
      );
      expect(done['kind'], AdminTaskKind.modelPull);
      expect(done['subject'], 'no-such-language');
      expect(done['state'], 'failed');
      expect(done['error'], contains('unknown language'));
      expect(api.tasks.anyRunning(AdminTaskKind.modelPull), isFalse);
    });

    test('同一个模型已在拉：不起第二份，回的是在跑的那条的 taskId', () async {
      final AdminApi api = await build();
      final Completer<AdminTaskOutcome> gate = Completer<AdminTaskOutcome>();
      final AdminTask running = api.tasks
          .start(
            AdminTaskKind.modelPull,
            subject: 'no-such-language',
            run: () => gate.future,
          )
          .task;
      final ({int status, Map<String, dynamic> json}) again = await call(
        api,
        'POST',
        '/api/admin/models/pull',
        <String, Object?>{'model': 'no-such-language'},
      );
      expect(again.json['started'], isFalse);
      expect(again.json['pulling'], isTrue);
      expect(again.json['taskId'], running.id);
      gate.complete(const AdminTaskOutcome());
    });

    test('补刮：回包带 taskId，终态带刮削状态；AI 识别不在待确认清单 404、不登记任务', () async {
      final AdminApi api = await build(startHost: true);
      final ({int status, Map<String, dynamic> json}) started = await call(
        api,
        'POST',
        '/api/admin/scrape/sweep',
      );
      expect(started.status, 200);
      expect(started.json['started'], isTrue);
      final Map<String, dynamic> done = await settled(
        api,
        started.json['taskId'] as String,
      );
      expect(done['kind'], AdminTaskKind.scrapeSweep);
      expect(done['state'], 'succeeded');
      final Map<String, dynamic> result = Map<String, dynamic>.from(
        done['result'] as Map,
      );
      expect(result['pending'], 0);
      expect((result['scrape'] as Map)['busy'], isFalse);

      final ({int status, Map<String, dynamic> json}) unknown = await call(
        api,
        'POST',
        '/api/admin/scrape/ai-identify',
        <String, Object?>{'id': 'w1'},
      );
      expect(unknown.status, 404);
      expect(api.tasks.list().map((AdminTask t) => t.kind), <String>[
        AdminTaskKind.scrapeSweep,
      ]);
    });

    test('补刮 / AI 识别：刮削没在跑时 503，不登记任务', () async {
      final AdminApi api = await build();
      expect((await call(api, 'POST', '/api/admin/scrape/sweep')).status, 503);
      expect(
        (await call(
          api,
          'POST',
          '/api/admin/scrape/ai-identify',
          <String, Object?>{'id': 'w1'},
        )).status,
        503,
      );
      expect(api.tasks.list(), isEmpty);
    });
  });
}
