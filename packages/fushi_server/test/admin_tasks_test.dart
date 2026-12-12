import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_cli/fushi_cli.dart' show processLocalEpoch;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_ai_identity.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_pending_note.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_server/src/admin/admin_api.dart';
import 'package:fushi_server/src/admin/admin_context.dart';
import 'package:fushi_server/src/admin/admin_task_outcomes.dart';
import 'package:fushi_server/src/admin/admin_tasks.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/headless_host.dart';
import 'package:fushi_server/src/host_bindings.dart';
import 'package:fushi_server/src/library_scanner.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:fushi_server/src/video_scrape_host.dart';
import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';
import 'support/fake_rwkv.dart';
import 'support/poll_until.dart';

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
      final String id = r.task.id.value;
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
      final AdminTask scan = tasks
          .start(AdminTaskKind.scan, run: () => never.future)
          .task;
      final List<AdminTask> pulls = <AdminTask>[];
      for (int i = 0; i < 4; i++) {
        pulls.add(
          tasks
              .start(
                AdminTaskKind.modelPull,
                subject: 'm$i',
                run: () async => const AdminTaskOutcome(),
              )
              .task,
        );
        await Future<void>.delayed(Duration.zero);
      }
      expect(tasks.list(), <AdminTask>[pulls[3], pulls[2], scan]);
      expect(tasks[scan.id.value]!.state, AdminTaskState.running);
      expect(tasks[pulls[0].id.value], isNull);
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
      resetEngineBindings();
      installServerHostBindings(config: config, paths: paths, log: log);
      final ServerPrefs prefs = await ServerPrefs.open(db);
      final ServerIdentity identity = await ServerIdentity.loadOrCreate(prefs);
      final HeadlessHost host = HeadlessHost(
        srsRwkvHttpClient: noNetworkHttpClient,
        config: config,
        paths: paths,
        db: db,
        prefs: prefs,
        identity: identity,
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
      late Map<String, dynamic> last;
      await pollUntil(
        () async {
          final ({int status, Map<String, dynamic> json}) r = await call(
            api,
            'GET',
            '/api/admin/tasks/$taskId',
          );
          expect(r.status, 200);
          last = r.json;
          return last['state'] != 'running';
        },
        reason: '任务 $taskId 结束',
        interval: const Duration(milliseconds: 5),
      );
      return last;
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
      expect(again.json['taskId'], running.id.value);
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
      expect(
        (done['result'] as Map).containsKey('pending'),
        isFalse,
        reason: '补刮器关了读不了库：不拿 0 冒充「没有待确认」',
      );
    });

    test('补刮任务的终态只跟这一轮的结果走', () {
      AdminTaskOutcome of(VideoScrapeSweepRound round) =>
          scrapeSweepTaskOutcome(round, result: const <String, Object?>{});
      AdminTaskOutcome batch(SourceScrapeReport report) => of(
        VideoScrapeSweepRound(
          status: VideoScrapeSweepStatus.completed,
          report: report,
        ),
      );
      // 干净跑完：认出一部、一部待确认、一部查无。
      final AdminTaskOutcome clean = batch(
        SourceScrapeReport(
          sourceIds: const <int>[1],
          totalWorks: 3,
          succeededWorks: 1,
          failedWorks: 1,
          pendingConfirmations: 1,
          errors: <SourceScrapeIssue>[
            scrapeIssue(VideoScrapePendingCause.notFound, '查无'),
          ],
        ),
      );
      expect(clean.succeeded, isTrue);
      expect(
        clean.summary,
        'batch finished: 3 works, 1 identified, 2 not identified, 0 failed',
      );
      // 一部都没认出来，但都是干净的结论：仍是成功。
      final AdminTaskOutcome nothingIdentified = batch(
        const SourceScrapeReport(
          sourceIds: <int>[1],
          totalWorks: 2,
          pendingConfirmations: 2,
        ),
      );
      expect(nothingIdentified.succeeded, isTrue);
      expect(nothingIdentified.summary, contains('0 identified'));
      // 有出错、且没有任何作品成功 → failed，摘要带错误。
      final AdminTaskOutcome allFailed = batch(
        SourceScrapeReport(
          sourceIds: const <int>[1],
          totalWorks: 3,
          failedWorks: 3,
          errors: <SourceScrapeIssue>[
            scrapeIssue(
              VideoScrapePendingCause.providerUnavailable,
              'HTTP 503',
            ),
            scrapeIssue(VideoScrapePendingCause.error, 'db is locked'),
            scrapeIssue(VideoScrapePendingCause.error, 'third'),
          ],
        ),
      );
      expect(allFailed.succeeded, isFalse);
      expect(
        allFailed.summary,
        'failed: 3 errors: HTTP 503; db is locked (+1 more)',
      );
      // AniDB 封禁期间整批被跳过：一条来源级记录，作品一部都没跑。
      final AdminTaskOutcome skipped = batch(
        SourceScrapeReport(
          sourceIds: const <int>[1],
          totalWorks: 4,
          failedWorks: 4,
          errors: <SourceScrapeIssue>[
            scrapeIssue(
              VideoScrapePendingCause.providerUnavailable,
              'AniDB banned, 4 works skipped',
            ),
          ],
        ),
      );
      expect(skipped.succeeded, isFalse);
      expect(skipped.summary, contains('AniDB banned'));
      // 有成功也有出错 → succeeded，摘要如实带出错数。
      final AdminTaskOutcome mixed = batch(
        SourceScrapeReport(
          sourceIds: const <int>[1],
          totalWorks: 2,
          succeededWorks: 1,
          failedWorks: 1,
          errors: <SourceScrapeIssue>[
            scrapeIssue(VideoScrapePendingCause.error, 'boom'),
          ],
        ),
      );
      expect(mixed.succeeded, isTrue);
      expect(
        mixed.summary,
        'batch finished: 2 works, 1 identified, 0 not identified, 1 failed; '
        '1 error: boom',
      );
      // 成功作品的侧车写入失败（不计 failedWorks）也要带出来。
      final AdminTaskOutcome sidecar = batch(
        const SourceScrapeReport(
          sourceIds: <int>[1],
          totalWorks: 1,
          succeededWorks: 1,
          errors: <SourceScrapeIssue>[
            SourceScrapeIssue(workTitle: 'w', message: 'nfo write failed'),
          ],
        ),
      );
      expect(sidecar.succeeded, isTrue);
      expect(sidecar.summary, endsWith('; 1 error: nfo write failed'));
      // 报告自己带 cancelled。
      final AdminTaskOutcome cancelledBatch = batch(
        const SourceScrapeReport(sourceIds: <int>[1], cancelled: true),
      );
      expect(cancelledBatch.succeeded, isFalse);
      expect(cancelledBatch.summary, 'cancelled');
      expect(
        of(
          const VideoScrapeSweepRound(status: VideoScrapeSweepStatus.completed),
        ).succeeded,
        isFalse,
        reason: '没有报告就无从说这一批成了',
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

    group('AI 识别任务的终态按报告的全部字段判', () {
      AdminTaskOutcome of(SourceScrapeReport report, {bool ai = true}) =>
          scrapeAiIdentifyTaskOutcome(report, aiAvailable: ai);
      Map<String, Object?> resultOf(AdminTaskOutcome outcome) =>
          Map<String, Object?>.from(outcome.result! as Map);

      test('认出来了 → succeeded / identified', () {
        final AdminTaskOutcome matched = of(
          const SourceScrapeReport(
            sourceIds: <int>[1],
            totalWorks: 1,
            succeededWorks: 1,
          ),
        );
        expect(matched.succeeded, isTrue);
        expect(matched.summary, 'identified');
        expect(resultOf(matched)['succeededWorks'], 1);
        // 资料源直接认出来的：这台主机有没有 AI 不影响结论。
        expect(
          of(
            const SourceScrapeReport(
              sourceIds: <int>[1],
              totalWorks: 1,
              succeededWorks: 1,
            ),
            ai: false,
          ).summary,
          'identified',
        );
      });

      test('干净跑完但没认出来（AI 没采用 / 查无）→ succeeded / not identified', () {
        final AdminTaskOutcome declined = of(
          SourceScrapeReport(
            sourceIds: const <int>[1],
            totalWorks: 1,
            pendingConfirmations: 1,
            warnings: <SourceScrapeIssue>[
              SourceScrapeIssue(
                workTitle: 'w',
                message: encodeVideoScrapeAiDeclinedNote(
                  const AiVideoIdentityDecision(key: null, confidence: 0.3),
                ),
              ),
            ],
          ),
        );
        expect(declined.succeeded, isTrue);
        expect(declined.summary, 'not identified');
        final AdminTaskOutcome notFound = of(
          SourceScrapeReport(
            sourceIds: const <int>[1],
            totalWorks: 1,
            failedWorks: 1,
            errors: <SourceScrapeIssue>[
              scrapeIssue(VideoScrapePendingCause.notFound, '查无'),
            ],
          ),
        );
        expect(notFound.succeeded, isTrue);
        expect(notFound.summary, 'not identified');
        expect(resultOf(notFound)['faultedWorks'], 0);
        expect(resultOf(notFound)['notIdentifiedWorks'], 1);
      });

      test('资料源 5xx / 写库抛错 → failed，摘要带错误', () {
        for (final VideoScrapePendingCause cause in <VideoScrapePendingCause>[
          VideoScrapePendingCause.providerUnavailable,
          VideoScrapePendingCause.error,
        ]) {
          final AdminTaskOutcome outcome = of(
            SourceScrapeReport(
              sourceIds: const <int>[1],
              totalWorks: 1,
              failedWorks: 1,
              errors: <SourceScrapeIssue>[scrapeIssue(cause, 'HTTP 503')],
            ),
          );
          expect(outcome.succeeded, isFalse, reason: '$cause');
          expect(outcome.summary, 'failed: 1 error: HTTP 503');
          expect(resultOf(outcome)['faultedWorks'], 1);
        }
      });

      test('AniDB 封禁期间作品整个被跳过（没真正跑）→ failed', () {
        final AdminTaskOutcome outcome = of(
          SourceScrapeReport(
            sourceIds: const <int>[1],
            totalWorks: 1,
            failedWorks: 1,
            errors: <SourceScrapeIssue>[
              scrapeIssue(
                VideoScrapePendingCause.providerUnavailable,
                'AniDB banned, 1 work skipped',
              ),
            ],
          ),
        );
        expect(outcome.succeeded, isFalse);
        expect(outcome.summary, contains('AniDB banned'));
      });

      test('只有失败计数、没有任何错误记录的报告也不当成没出错', () {
        final AdminTaskOutcome outcome = of(
          const SourceScrapeReport(
            sourceIds: <int>[1],
            totalWorks: 1,
            failedWorks: 1,
          ),
        );
        expect(outcome.succeeded, isFalse);
        expect(outcome.summary, contains('1 works failed'));
      });

      test('AI 请求失败 → failed（不是「AI 看过了没认出来」）', () {
        final AdminTaskOutcome outcome = of(
          SourceScrapeReport(
            sourceIds: const <int>[1],
            totalWorks: 1,
            pendingConfirmations: 1,
            warnings: <SourceScrapeIssue>[
              SourceScrapeIssue(
                workTitle: 'w',
                message: encodeVideoScrapeAiFailedNote('timeout'),
              ),
            ],
          ),
        );
        expect(outcome.succeeded, isFalse);
        expect(outcome.summary, 'failed: 1 error: AI request failed: timeout');
      });

      test('这台主机没有装配 / 指派 AI：没认出来 → failed（AI 根本没被问到）', () {
        final AdminTaskOutcome outcome = of(
          const SourceScrapeReport(
            sourceIds: <int>[1],
            totalWorks: 1,
            pendingConfirmations: 1,
          ),
          ai: false,
        );
        expect(outcome.succeeded, isFalse);
        expect(
          outcome.summary,
          contains('AI identification is not configured'),
        );
      });

      test('认出来了、但另有出错（侧车写入失败）→ succeeded，摘要带出错数', () {
        final AdminTaskOutcome outcome = of(
          const SourceScrapeReport(
            sourceIds: <int>[1],
            totalWorks: 1,
            succeededWorks: 1,
            errors: <SourceScrapeIssue>[
              SourceScrapeIssue(workTitle: 'w', message: 'nfo write failed'),
            ],
          ),
        );
        expect(outcome.succeeded, isTrue);
        expect(outcome.summary, 'identified; 1 error: nfo write failed');
        expect(resultOf(outcome)['errors']! as List, hasLength(1));
      });

      test('被取消 → failed / cancelled', () {
        final AdminTaskOutcome outcome = of(
          const SourceScrapeReport(sourceIds: <int>[1], cancelled: true),
        );
        expect(outcome.succeeded, isFalse);
        expect(outcome.summary, 'cancelled');
      });
    });

    test('扫描任务：有出错且一个条目都没处理成 → failed；处理成了一部分 → succeeded 带 errors N', () {
      final ScanSummary clean = ScanSummary()..videosAdded = 2;
      expect(scanTaskOutcome(clean).succeeded, isTrue);
      expect(scanTaskOutcome(clean).summary, contains('errors 0'));
      // 空库、没出错：没有可做的，不是失败。
      expect(scanTaskOutcome(ScanSummary()).succeeded, isTrue);

      final ScanSummary rootGone = ScanSummary()
        ..errors.add('anime: directory does not exist D:/gone');
      final AdminTaskOutcome failed = scanTaskOutcome(rootGone);
      expect(failed.succeeded, isFalse);
      expect(
        failed.summary,
        'failed: 1 error: anime: directory does not exist D:/gone',
      );
      expect((failed.result! as Map)['errors'], rootGone.errors);

      final ScanSummary partial = ScanSummary()
        ..videosSkipped = 3
        ..errors.add('D:/a.mkv: unreadable');
      final AdminTaskOutcome mixed = scanTaskOutcome(partial);
      expect(mixed.succeeded, isTrue);
      expect(mixed.summary, contains('errors 1'));
      expect((mixed.result! as Map)['errors'], partial.errors);
    });

    test('拉模型任务：下载流结束后模型没就绪 → failed', () {
      final AdminTaskOutcome ready = modelPullTaskOutcome(
        'ja',
        ready: true,
        obtainedBytes: 10,
        totalBytes: 10,
      );
      expect(ready.succeeded, isTrue);
      expect(ready.summary, 'model ja downloaded');
      final AdminTaskOutcome notReady = modelPullTaskOutcome(
        'ocr:custom',
        ready: false,
        obtainedBytes: 4,
        totalBytes: 10,
      );
      expect(notReady.succeeded, isFalse);
      expect(notReady.summary, contains('still not ready'));
      expect(notReady.summary, contains('4 of 10 bytes'));
      expect((notReady.result! as Map)['ready'], isFalse);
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

/// 协调器记进报告 errors 的一条带挂起原因标记的记录。
SourceScrapeIssue scrapeIssue(VideoScrapePendingCause cause, String reason) =>
    SourceScrapeIssue(
      workTitle: 'w',
      workKey: 'book:w',
      message: encodeVideoScrapePendingNote(
        VideoScrapePendingNote(
          cause: cause,
          aiOutcome: VideoScrapeAiOutcome.notAsked,
          candidateCount: 0,
          workKeys: const <String>['book:w'],
          reason: reason,
        ),
      ),
    );
