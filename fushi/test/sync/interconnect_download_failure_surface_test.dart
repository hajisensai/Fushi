import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        AstNode,
        Expression,
        FunctionBody,
        GuardedPattern,
        SwitchCase,
        SwitchMember,
        SwitchPatternCase;
import 'package:drift/native.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ops/ctl_download_support.dart';
import 'package:fushi/src/sync/interconnect_download_client.dart';
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/downloads/download_failures.dart'
    show DownloadUndoUnsupportedByHost;
import 'package:fushi_engine/sync/downloads/download_ops.dart'
    show DownloadDeleteOutcome, downloadDeleteOutcomeComplete;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/dart_decl_ast.dart' show DartSource, nodesOf, sameCode;
import '../helpers/source_guard.dart';

SwitchMember _switchCaseFor(AstNode scope, String patternSource) {
  final List<SwitchMember> found = <SwitchMember>[
    for (final SwitchMember member in nodesOf<SwitchMember>(scope))
      if (switch (member) {
        SwitchPatternCase(:final GuardedPattern guardedPattern) => sameCode(
          guardedPattern.toSource(),
          patternSource,
        ),
        SwitchCase(:final Expression expression) => sameCode(
          expression.toSource(),
          patternSource,
        ),
        _ => false,
      })
        member,
  ];
  expect(found, hasLength(1), reason: 'switch case $patternSource 应恰有 1 处');
  return found.single;
}

/// BUG-1561：互联下载的失败态**只写进内存、永远不上屏**，且任务表只增不减。
///
/// - 失败出口：[InterconnectDownloadManager.startVideoDownload] 标 failed + 存错误后
///   rethrow，唯一的 UI 消费点（视频首页远端占位卡）却只读 `isRunning` / `progressFor`。
///   下载与页面生命周期解耦（这是它的设计目的），所以失败常发生在用户已离开该页之后，
///   `_downloadRemote` 的 `if (!mounted) return;` 把那条 SnackBar 吃掉 → 用户等半天
///   回来，看到的还是一张什么都没发生的占位卡。
/// - 生命周期：`clearTask` 生产零调用，completed/failed 任务在 Map 里永久占格。
///
/// 修法两头：卡片上给失败态一个恒定出口（重进页面照样在，带真实错误文本，再点一次
/// 下载即重试；2026-10-25 材质定版后封面不再画角标，出口从封面角标
/// `RemoteDownloadFailedBadge` 挪到封面下的错误色副行 `_remoteDownloadMeta`），
/// 以及结束态有界保留。
void main() {
  group('InterconnectDownloadManager 结束态生命周期', () {
    late Directory dir;
    late InterconnectDownloadManager manager;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('fushi-dl-lifecycle');
      manager = InterconnectDownloadManager();
    });

    tearDown(() async {
      manager.dispose();
      if (dir.existsSync()) {
        try {
          dir.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    File dest(String name) => File('${dir.path}/$name');

    Future<void> runOk(String id) => manager.startVideoDownload(
      id: id,
      title: id,
      dest: dest('$id.mp4'),
      run:
          (
            File target, {
            void Function(double progress)? onProgress,
            void Function(int received, int? total)? onBytes,
            Future<void>? cancelSignal,
          }) async {},
    );

    test('结束态有界保留：超过 maxFinishedTasks 的最旧任务被淘汰（不再只增不减）', () async {
      const int cap = InterconnectDownloadManager.maxFinishedTasks;
      for (int i = 0; i < cap + 5; i++) {
        await runOk('v$i');
      }
      expect(manager.tasks.length, cap, reason: '结束态必须有界；旧实现一次会话下载多少条就永久占多少格');
      // 最旧的 5 个被淘汰，最新的还在。
      expect(manager.taskFor('v0'), isNull);
      expect(manager.taskFor('v4'), isNull);
      expect(manager.taskFor('v5'), isNotNull);
      expect(manager.taskFor('v${cap + 4}'), isNotNull);
    });

    test('重跑同一个 id（用户重试）把上一轮的结束态顶掉，不占两格', () async {
      await expectLater(
        manager.startVideoDownload(
          id: 'v1',
          title: 'v1',
          dest: dest('v1.mp4'),
          run:
              (
                File target, {
                void Function(double progress)? onProgress,
                void Function(int received, int? total)? onBytes,
                Future<void>? cancelSignal,
              }) => throw const SocketException('reset'),
        ),
        throwsA(isA<SocketException>()),
      );
      expect(manager.taskFor('v1')!.status, InterconnectDownloadStatus.failed);

      await runOk('v1');
      expect(
        manager.taskFor('v1')!.status,
        InterconnectDownloadStatus.completed,
      );
      expect(manager.tasks.length, 1);
    });

    test('running 任务永不被淘汰（状态槽不能悬空）', () async {
      const int cap = InterconnectDownloadManager.maxFinishedTasks;
      bool released = false;
      final Future<void> pending = manager.startVideoDownload(
        id: 'running',
        title: 'running',
        dest: dest('running.mp4'),
        run:
            (
              File target, {
              void Function(double progress)? onProgress,
              void Function(int received, int? total)? onBytes,
              Future<void>? cancelSignal,
            }) async {
              while (!released) {
                await Future<void>.delayed(const Duration(milliseconds: 1));
              }
            },
      );
      for (int i = 0; i < cap + 5; i++) {
        await runOk('v$i');
      }
      expect(
        manager.isRunning('running'),
        isTrue,
        reason: '进行中的任务被淘汰会让占位卡的进度环凭空消失',
      );
      released = true;
      await pending;
    });

    test('失败态存用户可读原因（BUG-1693：连接类错误 → 本地化文案，不上屏原始异常）', () async {
      await expectLater(
        manager.startVideoDownload(
          id: 'v1',
          title: 'v1',
          dest: dest('v1.mp4'),
          run:
              (
                File target, {
                void Function(double progress)? onProgress,
                void Function(int received, int? total)? onBytes,
                Future<void>? cancelSignal,
              }) => throw const SocketException('connection reset by peer'),
        ),
        throwsA(isA<SocketException>()),
      );
      final InterconnectDownloadTask task = manager.taskFor('v1')!;
      expect(task.status, InterconnectDownloadStatus.failed);
      // 角标 tooltip 的数据源：连接类失败给本地化网络文案，而不是
      // `SocketException: … errno = 1225` 这类开发者文本。
      expect(task.error, equals(t.sync_err_network));
      expect(task.error, isNot(contains('SocketException')));
    });

    test('BUG-1693 批审计：视频/书/纯 SRT 任务键域隔离，同名 id 三格并存不互相覆盖', () async {
      // 键派生本身必须把三个值域分开（视频历史键冻结为裸 id，书/SRT 加域前缀）。
      expect(InterconnectDownloadManager.bookTaskId('X'), isNot(equals('X')));
      expect(
        InterconnectDownloadManager.srtAudiobookTaskId('X'),
        isNot(equals(InterconnectDownloadManager.bookTaskId('X'))),
      );

      Future<void> ok(
        File target, {
        void Function(double progress)? onProgress,
        void Function(int received, int? total)? onBytes,
        Future<void>? cancelSignal,
      }) async {}

      await runOk('X'); // 视频任务（裸键）
      await manager.startBookDownload(
        downloadId: 'X',
        title: 'X',
        dest: dest('X.epub'),
        run: ok,
      );
      await manager.startSrtAudiobookDownload(
        identity: 'X',
        title: 'X',
        dest: dest('X.fushiaudio'),
        run: ok,
      );
      expect(
        manager.tasks.length,
        3,
        reason: '同名 id 的视频/书/SRT 任务必须各占一格；共享任务表撞键会互相顶掉状态',
      );
      expect(
        manager.taskFor('X')!.status,
        InterconnectDownloadStatus.completed,
      );
      expect(
        manager.taskFor(InterconnectDownloadManager.bookTaskId('X'))!.status,
        InterconnectDownloadStatus.completed,
      );
      expect(
        manager
            .taskFor(InterconnectDownloadManager.srtAudiobookTaskId('X'))!
            .status,
        InterconnectDownloadStatus.completed,
      );
    });

    test('书下载任务失败落账（与视频同一生命周期：failed + 本地化 error）', () async {
      await expectLater(
        manager.startBookDownload(
          downloadId: 'b1',
          title: 'b1',
          dest: dest('b1.epub'),
          run:
              (
                File target, {
                void Function(double progress)? onProgress,
                void Function(int received, int? total)? onBytes,
                Future<void>? cancelSignal,
              }) => throw const SocketException('connection refused'),
        ),
        throwsA(isA<SocketException>()),
      );
      final InterconnectDownloadTask task = manager.taskFor(
        InterconnectDownloadManager.bookTaskId('b1'),
      )!;
      expect(task.status, InterconnectDownloadStatus.failed);
      expect(task.error, equals(t.sync_err_network));
    });

    test('未知错误保留原文（friendly 回落不吞信息）', () async {
      await expectLater(
        manager.startVideoDownload(
          id: 'v2',
          title: 'v2',
          dest: dest('v2.mp4'),
          run:
              (
                File target, {
                void Function(double progress)? onProgress,
                void Function(int received, int? total)? onBytes,
                Future<void>? cancelSignal,
              }) => throw StateError('weird custom failure'),
        ),
        throwsA(isA<StateError>()),
      );
      final InterconnectDownloadTask task = manager.taskFor('v2')!;
      expect(task.status, InterconnectDownloadStatus.failed);
      expect(task.error, contains('weird custom failure'));
    });
  });

  group('远端占位卡把失败态渲染出来', () {
    String pageSource() => File(
      'lib/src/pages/implementations/home_video_page.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');

    test('副行下载态按任务状态分流：running → 进度，failed → 错误态带原文', () {
      // 2026-10-25 材质定版（2abfd1327b）：封面角标撤掉，下载态改由
      // `_remoteDownloadMeta` 产出副行（文字 + 进度 / 错误色）。契约不变：失败态
      // 必须单独分流出来，否则失败永远没有卡片出口（旧实现只看 isRunning）。
      final DartSource pageAst = DartSource.library(
        'lib/src/pages/implementations/home_video_page.dart',
      );
      final FunctionBody metaBody = pageAst.body(
        '_remoteDownloadMeta',
        owner: '_HomeVideoPageState',
      );
      // 验证 running 与 failed 两个分支均独立存在。
      _switchCaseFor(metaBody, 'InterconnectDownloadStatus.running');
      final String failedBranch = compactCode(
        pageAst.code(
          _switchCaseFor(metaBody, 'InterconnectDownloadStatus.failed'),
        ),
      );
      expect(
        failedBranch.contains('failed:true'),
        isTrue,
        reason: '失败分支必须标 failed，卡片才会按错误色渲染',
      );
      expect(
        failedBranch.contains("'remote_video_download_failed_\$safeKey'"),
        isTrue,
        reason: '失败态要有独立 key，供卡片与测试按状态定位',
      );
      expect(
        failedBranch.contains('task.error'),
        isTrue,
        reason: '副行必须带真实错误文本，否则用户只知道「失败了」',
      );
    });

    test('占位卡渲染的是这个分流后的下载态，不是裸 isRunning 判据', () {
      final String card = methodBody(
        pageSource(),
        '  Widget _buildRemoteVideoCard(',
      );
      expect(containsIdentifierCall(card, '_remoteDownloadMeta'), isTrue);
      final String code = compactCode(card);
      expect(
        code.contains('download?.label'),
        isTrue,
        reason: '副行文字必须优先取分流后的下载态（失败原文 / 进度）',
      );
      expect(
        code.contains('download?.key'),
        isTrue,
        reason: '副行 key 必须随下载态切换（失败 key 才能被定位）',
      );
      expect(
        code.contains('download?.failed??false?ShelfMetaTone.error'),
        isTrue,
        reason: '失败态必须以错误色渲染，不能与普通副行同色',
      );
      expect(
        RegExp(r'\.isRunning\(video\.id\)').hasMatch(maskComments(card)),
        isFalse,
        reason: '卡片直接读 isRunning 就等于把 failed 分支永久排除在渲染之外',
      );
    });
  });

  // 共享 host 通道（interconnect-client-no-shared-host-channel，步骤 7）：代下载
  // client 的请求整段受超时约束，探测按 host 选路而不是按存储顺序挨个试。
  group('代下载 client 走共享 host 通道', () {
    late FushiDatabase db;
    late SyncRepository repo;

    setUp(() async {
      resetInterconnectRaceCache();
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      repo = SyncRepository(db);
    });

    tearDown(() async {
      debugInterconnectAddressProbeOverride = null;
      resetInterconnectRaceCache();
      await db.close();
    });

    test('listJobs 遇到卡住的响应体：在请求超时内抛 unreachable', () async {
      await repo.setFushiClientUrls(const <FushiClientUrl>[
        FushiClientUrl(
          url: 'http://10.0.0.1:8080',
          deviceName: 'PC',
          token: 'tok',
        ),
      ]);
      final StreamController<List<int>> stuck = StreamController<List<int>>();
      // 没人听的 controller 的 close() 永不完成：不等它。
      addTearDown(() => unawaited(stuck.close()));
      final InterconnectDownloadClient client = InterconnectDownloadClient(
        repo: repo,
        httpClient: MockClient.streaming(
          (http.BaseRequest req, http.ByteStream body) async =>
              http.StreamedResponse(stuck.stream, 200),
        ),
        requestTimeout: const Duration(milliseconds: 200),
      );
      addTearDown(client.close);
      const HostDownloadTarget target = HostDownloadTarget(
        baseUrl: 'http://10.0.0.1:8080',
        deviceName: 'PC',
        backend: 'embedded',
      );
      await expectLater(
        client.listJobs(target),
        throwsA(
          isA<HostDownloadException>().having(
            (HostDownloadException e) => e.code,
            'code',
            'unreachable',
          ),
        ),
      ).timeout(const Duration(seconds: 3));
    });

    test('要撤销凭据的调用交给没有条件撤销命令的旧 host：发请求之前拒绝并关掉连接'
        '（拍板 pr5159c）', () async {
      int requests = 0;
      InterconnectDownloadClient newClient() => InterconnectDownloadClient(
        repo: repo,
        httpClient: MockClient((http.Request req) async {
          requests++;
          return http.Response('{}', 200);
        }),
      );
      const HostDownloadTarget old = HostDownloadTarget(
        baseUrl: 'http://10.0.0.1:8080',
        deviceName: 'PC',
        backend: 'embedded',
      );
      const HostDownloadTarget current = HostDownloadTarget(
        baseUrl: 'http://10.0.0.1:8080',
        deviceName: 'PC',
        backend: 'embedded',
        conditionalRestore: true,
      );
      expect(
        () => RemoteDownloadOpFacade.forCall(
          CtlDownloadDeviceRemote(old, newClient()),
          undoable: true,
        ),
        throwsA(
          isA<DownloadUndoUnsupportedByHost>()
              .having((DownloadUndoUnsupportedByHost e) => e.host, 'host', 'PC')
              .having(
                (DownloadUndoUnsupportedByHost e) => e.message,
                'message',
                allOf(contains('PC'), contains('device=local')),
              ),
        ),
      );
      expect(requests, 0);
      // 不记撤销的调用（下载页、CLI 直连）照旧能用旧 host；新 host 两种调用都行。
      for (final (HostDownloadTarget target, bool undoable)
          in <(HostDownloadTarget, bool)>[
            (old, false),
            (current, true),
            (current, false),
          ]) {
        final RemoteDownloadOpFacade facade = RemoteDownloadOpFacade.forCall(
          CtlDownloadDeviceRemote(target, newClient()),
          undoable: undoable,
        );
        expect(facade.remote, isTrue);
        expect(facade.device, 'PC');
        facade.release();
      }
      expect(requests, 0);
    });

    test(
      '删除部分成功（host 回 200 + undeletedFiles）：delete() 如实读回，不当完整删除（BUG-5864）',
      () async {
        await repo.setFushiClientUrls(const <FushiClientUrl>[
          FushiClientUrl(
            url: 'http://10.0.0.1:8080',
            deviceName: 'PC',
            token: 'tok',
          ),
        ]);
        final InterconnectDownloadClient client = InterconnectDownloadClient(
          repo: repo,
          httpClient: MockClient((http.Request req) async {
            expect(req.method, 'DELETE');
            expect(req.url.queryParameters['deleteFiles'], 'true');
            return http.Response(
              jsonEncode(<String, Object?>{
                'ok': true,
                'jobId': 'j1',
                'deletedFiles': false,
                'undeletedFiles': <String>['/dl/E01.mkv'],
                'retainedTorrent': 'c' * 40,
                'message': 'still in use: /dl/E01.mkv',
              }),
              200,
            );
          }),
        );
        addTearDown(client.close);
        const HostDownloadTarget target = HostDownloadTarget(
          baseUrl: 'http://10.0.0.1:8080',
          deviceName: 'PC',
          backend: 'embedded',
          deleteFilesParam: true,
        );
        final DownloadDeleteOutcome outcome = await client.delete(
          target,
          'j1',
          deleteFiles: true,
        );
        expect(outcome.deletedFiles, isFalse);
        expect(outcome.undeletedFiles, <String>['/dl/E01.mkv']);
        // 种子没能从 host 的下载后端摘掉（BUG-6279）同样读回，不当完整删除。
        expect(outcome.retainedTorrent, 'c' * 40);
        expect(downloadDeleteOutcomeComplete(outcome), isFalse);
        expect(outcome.message, contains('E01.mkv'));
      },
    );

    test('同一 hostId 的死 LAN + 活 https：probe() 直接选中活地址', () async {
      const String fp =
          'aa:bb:cc:dd:ee:ff:00:11:22:33:44:55:66:77:88:99:'
          'aa:bb:cc:dd:ee:ff:00:11:22:33:44:55:66:77:88:99';
      await repo.setFushiClientUrls(const <FushiClientUrl>[
        FushiClientUrl(
          url: 'http://192.168.1.5:8080',
          hostId: 'h1',
          token: 'tok',
        ),
        FushiClientUrl(
          url: 'https://pc.example.net:8443',
          hostId: 'h1',
          fingerprintSha256: fp,
          deviceName: 'PC',
          token: 'tok',
        ),
      ]);
      debugInterconnectAddressProbeOverride =
          (FushiClientUrl c, String? hostId) async => c.url.startsWith('https');
      int lanRequests = 0;
      final InterconnectDownloadClient client = InterconnectDownloadClient(
        repo: repo,
        // 死 LAN：请求石沉大海。
        httpClient: MockClient((http.Request req) {
          lanRequests++;
          return Completer<http.Response>().future;
        }),
        pinnedClientFactory: (String pin) => MockClient(
          (http.Request req) async => http.Response(
            jsonEncode(<String, Object?>{
              'downloads': <String, Object?>{
                'supported': true,
                'backend': 'embedded',
              },
            }),
            200,
          ),
        ),
        probeTimeout: const Duration(seconds: 30),
      );
      addTearDown(client.close);
      final HostDownloadTarget? target = await client.probe().timeout(
        const Duration(seconds: 3),
      );
      expect(target, isNotNull);
      expect(target!.backend, 'embedded');
      expect(target.isPeer('https://pc.example.net:8443'), isTrue);
      expect(target.isPeer('http://192.168.1.5:8080'), isTrue);
      expect(lanRequests, 0, reason: '没核对过身份的死 LAN 不该先吃掉整段探测超时');
    });
  });
}
