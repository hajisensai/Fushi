import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_cli/fushi_cli.dart' show processLocalEpoch;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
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
import 'package:fushi_server/src/video_scrape_host.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';
import 'support/fake_rwkv.dart';

/// admin API 后台动作的任务身份：启动回包带 `taskId`，`GET /api/admin/tasks/<id>`
/// 读得到终态（成功 / 失败都有），同一动作同一对象不并发跑第二份。
void main() {
  group('AdminTasks（进程内任务表）', () {
    test('成功：running → succeeded，带摘要与结果', () async {
      final AdminTasks tasks = AdminTasks();
      final Completer<AdminTaskOutcome> gate = Completer<AdminTaskOutcome>();
      final ({AdminTask task, bool started}) r = tasks.start(
        AdminTaskKind.scan,
        run: () => gate.future,
      );
      expect(r.started, isTrue);
      // id 带本进程的纪元：服务端重启后（空表）旧 id 查不到，也不会被新任务撞上。
      final String id = r.task.id;
      expect(id, startsWith('task-$processLocalEpoch-'));
      expect(AdminTasks()[id], isNull);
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
      final Map<String, Object?> json = tasks[id]!.toJson();
      expect(json['taskId'], id);
      expect(json['kind'], 'scan');
      expect(json['state'], 'succeeded');
      expect(json['summary'], 'videos +1');
      expect(json['result'], <String, Object?>{'errors': <String>[]});
      expect(json.containsKey('finishedAt'), isTrue);
      expect(() => jsonEncode(json), returnsNormally);
      expect(tasks.running(AdminTaskKind.scan), isNull);
    });

    test('失败有终态：抛异常 → failed + error，并交给 onError；没跑成 → failed + 摘要', () async {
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
            run: () async =>
                const AdminTaskOutcome(succeeded: false, summary: 'cancelled'),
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
      expect(unmet.summary, 'cancelled');
      expect(unmet.error, isNull);
    });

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
      final AdminTasks tasks = AdminTasks(keepFinished: 2);
      final Completer<AdminTaskOutcome> never = Completer<AdminTaskOutcome>();
      final String scan = tasks
          .start(AdminTaskKind.scan, run: () => never.future)
          .task
          .id;
      final List<String> pulls = <String>[];
      for (int i = 0; i < 4; i++) {
        pulls.add(
          tasks
              .start(
                AdminTaskKind.modelPull,
                subject: 'm$i',
                run: () async => const AdminTaskOutcome(),
              )
              .task
              .id,
        );
        await Future<void>.delayed(Duration.zero);
      }
      expect(tasks.list().map((AdminTask t) => t.id), <String>[
        pulls[3],
        pulls[2],
        scan,
      ]);
      expect(tasks[scan]!.state, AdminTaskState.running);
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
      expect(done['summary'], 'nothing to scrape');
      expect(result['status'], 'nothingToDo');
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

    test('补刮撞上在跑的刮削 / 扫描：任务一直 running，再调一次回同一条；'
        '门空了、兑现的那一轮跑完才进终态', () async {
      final AdminApi api = await build(startHost: true);
      final ServerVideoScrape scrape = api.ctx.host.videoScrape!;
      // 占住刮削互斥门（与来源扫描、手动刮削批次占的是同一把）。
      final Completer<void> gate = Completer<void>();
      final Future<void> holding = scrape.controller.tryRunSourceScan<void>(
        1,
        () => gate.future,
      )!;
      expect(scrape.controller.isBusy, isTrue);

      final ({int status, Map<String, dynamic> json}) started = await call(
        api,
        'POST',
        '/api/admin/scrape/sweep',
      );
      expect(started.json['started'], isTrue);
      final String taskId = started.json['taskId'] as String;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(
        (await call(api, 'GET', '/api/admin/tasks/$taskId')).json['state'],
        'running',
        reason: '这次请求对应的那一轮还没跑：不能报终态',
      );
      final ({int status, Map<String, dynamic> json}) again = await call(
        api,
        'POST',
        '/api/admin/scrape/sweep',
      );
      expect(again.json['started'], isFalse);
      expect(again.json['taskId'], taskId);

      gate.complete();
      await holding;
      final Map<String, dynamic> done = await settled(api, taskId);
      expect(done['state'], 'succeeded');
      expect((done['result'] as Map)['status'], 'nothingToDo');
    });

    test('补刮器已关：任务如实落成 failed（cancelled），不报成功', () async {
      final AdminApi api = await build(startHost: true);
      api.ctx.host.videoScrape!.close();
      final ({int status, Map<String, dynamic> json}) started = await call(
        api,
        'POST',
        '/api/admin/scrape/sweep',
      );
      final Map<String, dynamic> done = await settled(
        api,
        started.json['taskId'] as String,
      );
      expect(done['state'], 'failed');
      expect(done['summary'], 'cancelled');
      expect((done['result'] as Map)['status'], 'cancelled');
    });

    test('补刮任务的终态只跟这一轮的结果走', () {
      AdminTaskOutcome of(VideoScrapeSweepRound round) =>
          scrapeSweepTaskOutcome(round, result: const <String, Object?>{});
      final AdminTaskOutcome completed = of(
        const VideoScrapeSweepRound(
          status: VideoScrapeSweepStatus.completed,
          report: SourceScrapeReport(
            sourceIds: <int>[1],
            totalWorks: 3,
            succeededWorks: 1,
            failedWorks: 1,
            pendingConfirmations: 1,
          ),
        ),
      );
      expect(completed.succeeded, isTrue, reason: '批次跑完即成功，个别作品没认出看报告');
      expect(
        completed.summary,
        'batch finished: 3 works, 1 identified, 1 failed, '
        '1 pending confirmation',
      );
      expect(
        of(
          const VideoScrapeSweepRound(
            status: VideoScrapeSweepStatus.nothingToDo,
          ),
        ).succeeded,
        isTrue,
      );
      final AdminTaskOutcome failed = of(
        VideoScrapeSweepRound(
          status: VideoScrapeSweepStatus.failed,
          error: StateError('batch exploded'),
        ),
      );
      expect(failed.succeeded, isFalse);
      expect(failed.summary, contains('batch exploded'));
      for (final VideoScrapeSweepStatus notRun in <VideoScrapeSweepStatus>[
        VideoScrapeSweepStatus.cancelled,
        VideoScrapeSweepStatus.disabled,
        VideoScrapeSweepStatus.deferred,
      ]) {
        expect(
          of(VideoScrapeSweepRound(status: notRun)).succeeded,
          isFalse,
          reason: '$notRun：这一批没跑成',
        );
      }
    });

    test('AI 识别跑完就是 succeeded：没认出来写在摘要里；被取消才是 failed', () {
      final Map<String, Object?> notIdentified = <String, Object?>{
        'totalWorks': 1,
        'succeededWorks': 0,
        'pendingConfirmations': 1,
        'cancelled': false,
      };
      final AdminTaskOutcome unmatched = scrapeAiIdentifyTaskOutcome(
        notIdentified,
      );
      expect(unmatched.succeeded, isTrue);
      expect(unmatched.summary, 'not identified');
      expect(unmatched.result, same(notIdentified));

      final AdminTaskOutcome matched = scrapeAiIdentifyTaskOutcome(
        <String, Object?>{'succeededWorks': 1, 'cancelled': false},
      );
      expect(matched.succeeded, isTrue);
      expect(matched.summary, 'identified');

      final AdminTaskOutcome cancelled = scrapeAiIdentifyTaskOutcome(
        <String, Object?>{'succeededWorks': 0, 'cancelled': true},
      );
      expect(cancelled.succeeded, isFalse);
      expect(cancelled.summary, 'cancelled');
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
