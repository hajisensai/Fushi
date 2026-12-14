import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_library_tasks.dart';
import 'package:fushi/src/ops/ctl_online_support.dart';
import 'package:fushi/src/ops/ctl_video_discovery_routes.dart';
import 'package:fushi/src/ops/ctl_video_player_support.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/memory_prefs.dart';

/// longRunning 操作的状态读数（spec §6.1）：真实描述 + 真实目录装配，状态路由换成
/// 内存替身（同 METHOD + pattern）。每种状态来源验「进行中 → 非终态」「完成 →
/// succeeded」「失败 → 终态且未成功」，以及 taskIdOf 能从真实结果形状里取到 id
/// （能用真实序列化函数的都用真实的：视频任务、有声书任务、小说下载任务）。

class _FakeApp implements AppModel {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('状态测试不应访问 AppModel.${invocation.memberName}');

  @override
  late final PreferencesRepository prefsRepo = _FakeAppPrefs(fixedTestPrefs());
}

/// [_FakeApp] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _FakeAppPrefs extends PreferencesRepository {
  _FakeAppPrefs(super.base) : super.sharing();

  @override
  bool moduleEnabled(ModuleId module) => true;
}

class _FakeRef implements WidgetRef {
  final _FakeApp app = _FakeApp();

  @override
  T read<T>(ProviderListenable<T> provider) => app as T;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('状态测试不应访问 ref.${invocation.memberName}');
}

typedef _Handler = Future<Object?> Function(CtlCall call);

class _World {
  final VideoRemoteJobRegistry videoJobs = VideoRemoteJobRegistry();
  final LibraryCtlTaskRegistry libraryTasks = LibraryCtlTaskRegistry();
  final Map<String, Map<String, Object?>> downloads =
      <String, Map<String, Object?>>{};
  final Map<String, Map<String, Object?>> transcribeJobs =
      <String, Map<String, Object?>>{};
  final Map<String, CtlOnlineTask> onlineTasks = <String, CtlOnlineTask>{};
  final List<Map<String, Object?>> mangaJobs = <Map<String, Object?>>[];

  static Never _missing(String what) => throw CtlFailure.notFound(what);

  /// 下载任务的读数走已迁到 OpSpec 的 `downloads.job.get`（kit.invoke 按声明对象找），
  /// 替身同样按声明绑。
  FushiOp downloadGet() => AppDownloadOps.getOne.bind(
    handler: (OpArgs args) async =>
        downloads[args.requiredText(DownloadOps.id)] ?? _missing('download'),
  );

  Map<String, _Handler> handlers() => <String, _Handler>{
    'GET /api/admin/video/jobs/:id': (CtlCall c) async =>
        ctlVideoJobJson(videoJobs[c.params['id']!] ?? _missing('job')),
    'GET /api/admin/library/audiobook/tasks/:id': (CtlCall c) async =>
        (libraryTasks.byId(c.params['id']!) ?? _missing('task')).toJson(),
    'GET /api/admin/library/audiobook/jobs/:id': (CtlCall c) async =>
        transcribeJobs[c.params['id']] ?? _missing('job'),
    'GET /api/admin/online/tasks/:id': (CtlCall c) async =>
        (onlineTasks[c.params['id']] ?? _missing('task')).toJson(),
    'GET /api/admin/online/manga-downloads': (CtlCall c) async =>
        <String, Object?>{
          'jobs': <Map<String, Object?>>[
            for (final Map<String, Object?> j in mangaJobs)
              if (c.optString('book') == null ||
                  j['bookKey'] == c.optString('book'))
                j,
          ],
        },
  };
}

void main() {
  late _World world;
  late OpCatalog catalog;

  setUp(() {
    world = _World();
    final OpContext context = OpContext(ref: _FakeRef());
    final Map<String, _Handler> fakes = world.handlers();
    // 已迁到 OpSpec 的操作，状态读数经 `kit.invoke` 按声明对象找目标；那个 kit 在
    // buildDomainOpRoutes 里挂的是替换前的路由表。这些操作对着替换后的表重建一份，
    // 读数才落到替身上（生产里两张表是同一张）。
    final OpDescribeKit kit = OpDescribeKit(context);
    final Map<OpSpec, FushiOp> rebuilt = <OpSpec, FushiOp>{
      for (final FushiOp op in buildVideoDiscoveryOps(kit)) op.decl: op,
    };
    final List<CtlRoute> routes = <CtlRoute>[
      for (final CtlRoute route in buildDomainOpRoutes(context))
        if (fakes['${route.method} ${route.pattern}'] case final _Handler fake)
          CtlRoute(route.method, route.pattern, fake)
        else if (identical(route.op?.decl, AppDownloadOps.getOne))
          world.downloadGet().route
        else if (rebuilt[route.op?.decl] case final FushiOp op)
          op.route
        else
          route,
    ];
    kit.attach(routes);
    final Set<String> registered = <String>{
      for (final CtlRoute r in routes) '${r.method} ${r.pattern}',
    };
    expect(
      fakes.keys.where((String k) => !registered.contains(k)),
      isEmpty,
      reason: '替身对应的路由必须真实存在',
    );
    catalog = buildAppOpCatalog(context, routes);
  });

  FushiOp op(String id) {
    final FushiOp op = catalog[id]!;
    expect(op.longRunning, isTrue, reason: id);
    expect(op.taskStatus, isNotNull, reason: id);
    return op;
  }

  Future<OpTaskStatus> status(String id, String taskId) =>
      op(id).taskStatus!(taskId);

  group('视频页任务（GET /api/admin/video/jobs/:id）', () {
    for (final String id in <String>[
      'video.player.subtitle.ocr',
      'video.player.subtitle.transcribe',
      'video.player.subtitle.align',
      'video.player.clip',
      'video.subtitle.generate',
    ]) {
      test('$id：running → 非终态；succeeded / failed / cancelled 各自映射', () async {
        final VideoRemoteJob job = world.videoJobs.start(
          kind: VideoRemoteJobKind.values.first,
          bookUid: 'v/1',
        );
        // 执行结果就是 ctlVideoJobJson（顶层 id，不是 taskId / jobId）。
        expect(op(id).taskIdFrom(ctlVideoJobJson(job)), job.id.value);
        expect((await status(id, job.id.value)).terminal, isFalse);

        job.succeed(<String, Object?>{'path': '/clips/a b.mp4'});
        final OpTaskStatus ok = await status(id, job.id.value);
        expect(ok.terminal, isTrue);
        expect(ok.succeeded, isTrue);
        expect(ok.summary, contains('a b.mp4'));

        final VideoRemoteJob bad = world.videoJobs.start(
          kind: VideoRemoteJobKind.values.first,
          bookUid: 'v/1',
        )..fail('asr_failed', 'model missing');
        final OpTaskStatus failed = await status(id, bad.id.value);
        expect(failed.terminal, isTrue);
        expect(failed.succeeded, isFalse);
        expect(failed.summary, contains('model missing'));

        final VideoRemoteJob cancelled = world.videoJobs.start(
          kind: VideoRemoteJobKind.values.first,
          bookUid: 'v/1',
        )..fail('cancelled', 'cancelled');
        final OpTaskStatus c = await status(id, cancelled.id.value);
        expect(c.terminal && !c.succeeded, isTrue);
      });
    }
  });

  group('下载中心任务（downloads.job.get）', () {
    const String id = 'video.discovery.acquire';

    test('入队结果顶层 jobId；active → 非终态，completed → 成功', () async {
      expect(
        op(id).taskIdFrom(<String, Object?>{'jobId': 'job-7', 'title': 'X'}),
        'job-7',
      );
      world.downloads['job-7'] = <String, Object?>{
        'jobId': 'job-7',
        'title': 'Frieren 01',
        'lifecycle': 'active',
        'stage': 'download',
      };
      expect((await status(id, 'job-7')).terminal, isFalse);
      world.downloads['job-7']!['lifecycle'] = 'completed';
      final OpTaskStatus ok = await status(id, 'job-7');
      expect(ok.terminal && ok.succeeded, isTrue);
      expect(ok.summary, contains('Frieren 01'));
    });

    test('failed / needsAttention → 终态未成功并带 lastError', () async {
      world.downloads['job-8'] = <String, Object?>{
        'jobId': 'job-8',
        'title': 'Y',
        'lifecycle': 'needsAttention',
        'lastError': 'no seeders',
      };
      final OpTaskStatus stalled = await status(id, 'job-8');
      expect(stalled.terminal, isTrue);
      expect(stalled.succeeded, isFalse);
      expect(stalled.summary, contains('no seeders'));
      world.downloads['job-8']!['lifecycle'] = 'failed';
      expect((await status(id, 'job-8')).succeeded, isFalse);
    });

    test('直链任务（direct:）：running → 非终态，done → 成功，failed → 失败', () async {
      world.downloads['direct:3'] = <String, Object?>{
        'jobId': 'direct:3',
        'title': 'Z',
        'lifecycle': 'running',
        'stage': 'direct',
      };
      expect((await status(id, 'direct:3')).terminal, isFalse);
      world.downloads['direct:3']!['lifecycle'] = 'done';
      expect((await status(id, 'direct:3')).succeeded, isTrue);
      world.downloads['direct:3']!['lifecycle'] = 'failed';
      final OpTaskStatus failed = await status(id, 'direct:3');
      expect(failed.terminal && !failed.succeeded, isTrue);
    });
  });

  group('有声书附着 / 重匹配（GET /api/admin/library/audiobook/tasks/:id）', () {
    for (final String id in <String>[
      'library.audiobook.attach',
      'library.audiobook.rematch',
    ]) {
      test('$id：真实任务 JSON 取 id；running → done / failed', () async {
        final Completer<Map<String, Object?>> gate =
            Completer<Map<String, Object?>>();
        final LibraryCtlTask task = world.libraryTasks.start(
          kind: 'attach',
          key: 'book:b1',
          run: (LibraryCtlTask t) => gate.future,
          describe: (Object e) => '$e',
        );
        expect(op(id).taskIdFrom(task.toJson()), task.id.value);
        expect((await status(id, task.id.value)).terminal, isFalse);
        gate.complete(<String, Object?>{'cues': 12});
        await task.whenDone;
        final OpTaskStatus ok = await status(id, task.id.value);
        expect(ok.terminal && ok.succeeded, isTrue);

        final LibraryCtlTask bad = world.libraryTasks.start(
          kind: 'rematch',
          key: 'book:b2',
          run: (LibraryCtlTask t) async => throw StateError('no cues'),
          describe: (Object e) => 'boom: $e',
        );
        await bad.whenDone;
        final OpTaskStatus failed = await status(id, bad.id.value);
        expect(failed.terminal, isTrue);
        expect(failed.succeeded, isFalse);
        expect(failed.summary, contains('boom'));
      });
    }
  });

  group('有声书转录（GET /api/admin/library/audiobook/jobs/:id）', () {
    const String id = 'library.audiobook.transcribe';

    test('queued / running → 非终态；done → 成功；failed → 失败', () async {
      expect(
        op(id).taskIdFrom(<String, Object?>{'id': 'tj1', 'status': 'queued'}),
        'tj1',
      );
      world.transcribeJobs['tj1'] = <String, Object?>{
        'id': 'tj1',
        'title': 'Book',
        'status': 'queued',
      };
      expect((await status(id, 'tj1')).terminal, isFalse);
      world.transcribeJobs['tj1']!['status'] = 'running';
      expect((await status(id, 'tj1')).terminal, isFalse);
      world.transcribeJobs['tj1']!
        ..['status'] = 'done'
        ..['resultKey'] = 'srt:42';
      final OpTaskStatus ok = await status(id, 'tj1');
      expect(ok.terminal && ok.succeeded, isTrue);
      expect(ok.summary, contains('srt:42'));
      world.transcribeJobs['tj1']!
        ..['status'] = 'failed'
        ..['error'] = 'decoder crashed';
      final OpTaskStatus failed = await status(id, 'tj1');
      expect(failed.terminal && !failed.succeeded, isTrue);
      expect(failed.summary, contains('decoder crashed'));
    });
  });

  group('在线源下载（online.source.download）', () {
    const String id = 'online.source.download';

    test('novel：真实任务 JSON → novel:<id>；running / done / failed', () async {
      final CtlOnlineTask task = CtlOnlineTaskRegistry().start(
        kind: 'novel',
        title: 'Novel',
        total: 10,
      );
      world.onlineTasks[task.id.value] = task;
      final String? taskId = op(id).taskIdFrom(task.toJson());
      expect(taskId, 'novel:${task.id}');
      expect((await status(id, taskId!)).terminal, isFalse);
      task
        ..status = 'done'
        ..done = 10;
      final OpTaskStatus ok = await status(id, taskId);
      expect(ok.terminal && ok.succeeded, isTrue);
      expect(ok.summary, contains('10/10'));
      task
        ..status = 'failed'
        ..error = 'site down';
      final OpTaskStatus failed = await status(id, taskId);
      expect(failed.terminal && !failed.succeeded, isTrue);
      expect(failed.summary, contains('site down'));
    });

    test('manga：只汇总这次入队的任务，旧任务不算', () async {
      world.mangaJobs.add(<String, Object?>{
        'id': 'old',
        'bookKey': 'm1',
        'status': 'failed',
        'createdAt': 1,
      });
      final String? taskId = op(id).taskIdFrom(<String, Object?>{
        'kind': 'manga',
        'bookKey': 'm1',
        'title': 'Manga',
        'queued': 2,
        'lockedSkipped': 0,
        'jobIds': <String>['j1', 'j2'],
      });
      expect(taskId, 'manga:j1,j2');
      for (final String j in <String>['j1', 'j2']) {
        world.mangaJobs.add(<String, Object?>{
          'id': j,
          'bookKey': 'm1',
          'chapter': 'Ch $j',
          'status': 'queued',
          'createdAt': 10,
        });
      }
      expect((await status(id, taskId!)).terminal, isFalse);
      world.mangaJobs[1]['status'] = 'done';
      world.mangaJobs[2]['status'] = 'running';
      expect((await status(id, taskId)).terminal, isFalse);
      world.mangaJobs[2]['status'] = 'done';
      final OpTaskStatus ok = await status(id, taskId);
      expect(ok.terminal && ok.succeeded, isTrue, reason: '旧的失败任务不属于这批');
      world.mangaJobs[2]
        ..['status'] = 'failed'
        ..['error'] = 'HTTP 403';
      final OpTaskStatus failed = await status(id, taskId);
      expect(failed.terminal && !failed.succeeded, isTrue);
      expect(failed.summary, contains('HTTP 403'));
    });

    test('manga：同一本书再入队一批，两批各读各的，新批次不顶掉旧批次', () async {
      Map<String, Object?> job(String jobId, String status) =>
          <String, Object?>{
            'id': jobId,
            'bookKey': 'm1',
            'chapter': 'Ch $jobId',
            'status': status,
            'createdAt': 10,
          };
      String batch(List<String> jobIds) => op(id).taskIdFrom(<String, Object?>{
        'kind': 'manga',
        'bookKey': 'm1',
        'queued': jobIds.length,
        'jobIds': jobIds,
      })!;
      world.mangaJobs.addAll(<Map<String, Object?>>[
        job('a1', 'done'),
        job('a2', 'failed')..['error'] = 'HTTP 403',
      ]);
      final String first = batch(<String>['a1', 'a2']);
      // 第二批入队章数相同、更晚入队——旧的「这本书最近入队的 N 个」会把它认成第一批。
      world.mangaJobs.addAll(<Map<String, Object?>>[
        job('b1', 'queued')..['createdAt'] = 20,
        job('b2', 'queued')..['createdAt'] = 20,
      ]);
      final String second = batch(<String>['b1', 'b2']);
      expect(second, isNot(first));

      final OpTaskStatus firstStatus = await status(id, first);
      expect(firstStatus.terminal && !firstStatus.succeeded, isTrue);
      expect(firstStatus.summary, contains('HTTP 403'));
      expect(
        (firstStatus.data! as Map<String, Object?>)['jobs'],
        hasLength(2),
        reason: '第二批的任务不进第一批的汇总',
      );
      expect((await status(id, second)).terminal, isFalse);
      world.mangaJobs[2]['status'] = 'done';
      world.mangaJobs[3]['status'] = 'done';
      final OpTaskStatus secondStatus = await status(id, second);
      expect(secondStatus.terminal && secondStatus.succeeded, isTrue);
      expect(secondStatus.summary, contains('2/2'));
    });

    test('manga：这批任务被删掉一部分 → 不算成功；全没了 / 旧形状的 id → 404', () async {
      world.mangaJobs.add(<String, Object?>{
        'id': 'j1',
        'bookKey': 'm1',
        'status': 'done',
      });
      final OpTaskStatus partial = await status(id, 'manga:j1,j2');
      expect(partial.terminal && !partial.succeeded, isTrue);
      expect(partial.summary, contains('1/2'));
      expect(partial.summary, contains('removed'));
      await expectLater(
        status(id, 'manga:gone1,gone2'),
        throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 404),
        ),
      );
      // 升级前的存档对话记着的 `manga:<章数>:<bookKey>`：认不出是哪一批，按已不在
      // 结束，不去读这本书现在队列里的任务。
      await expectLater(
        status(id, 'manga:1:m1'),
        throwsA(
          isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 404),
        ),
      );
    });

    test('manga 全部被锁跳过（没有入队任务）/ anime 剧集 → 不追踪', () {
      expect(
        op(id).taskIdFrom(<String, Object?>{
          'kind': 'manga',
          'bookKey': 'm1',
          'queued': 0,
          'jobIds': <String>[],
        }),
        isNull,
      );
      expect(
        op(id).taskIdFrom(<String, Object?>{
          'kind': 'anime',
          'queued': 2,
          'taskIds': <String>['e1', 'e2'],
        }),
        isNull,
      );
    });
  });
}
