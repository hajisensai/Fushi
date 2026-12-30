import 'dart:async';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_ai_identity.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_pending_note.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart'
    show VideoSourceScrapeWork;

void main() {
  SourceLibraryRow source(int id) => SourceLibraryRow(
    id: id,
    label: 'source-$id',
    mediaKind: 'video',
    lastScanId: 0,
    transport: 'local',
    rootPath: 'D:/source-$id',
    recursive: true,
    videoGroupingMode: 'series',
    isPrivate: false,
    autoScan: false,
    configJson: null,
    mediaCount: 0,
    lastScannedAt: null,
    lastScanError: null,
    sortOrder: 0,
    createdAt: 1,
  );

  group('报告里的「出错」与「干净没认出来」', () {
    SourceScrapeIssue noted(VideoScrapePendingCause cause, String reason) =>
        SourceScrapeIssue(
          workTitle: 'w',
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

    test('原因码逐个表态：只有资料源不可用与出错算出错', () {
      expect(
        <VideoScrapePendingCause>[
          for (final VideoScrapePendingCause cause
              in VideoScrapePendingCause.values)
            if (cause.isFault) cause,
        ],
        <VideoScrapePendingCause>[
          VideoScrapePendingCause.providerUnavailable,
          VideoScrapePendingCause.error,
        ],
      );
    });

    test('查无记在 errors / failedWorks 里，但不算出错', () {
      final SourceScrapeReport report = SourceScrapeReport(
        sourceIds: const <int>[1],
        totalWorks: 2,
        failedWorks: 1,
        pendingConfirmations: 1,
        errors: <SourceScrapeIssue>[
          noted(VideoScrapePendingCause.notFound, '查无'),
        ],
      );
      expect(report.errors.single.isFault, isFalse);
      expect(report.errors.single.reason, '查无');
      expect(report.faults, isEmpty);
      expect(report.faultedWorks, 0);
      expect(report.unidentifiedWorks, 2);
    });

    test('资料源不可用 / 出错 / 不带标记的条目都是出错；封禁跳过一条记录顶多部作品', () {
      final SourceScrapeReport report = SourceScrapeReport(
        sourceIds: const <int>[1],
        totalWorks: 6,
        succeededWorks: 1,
        failedWorks: 5,
        errors: <SourceScrapeIssue>[
          noted(VideoScrapePendingCause.notFound, '查无'),
          noted(VideoScrapePendingCause.error, 'db exploded'),
          // 封禁后整批跳过：一条来源级记录，failedWorks 加的是作品数（这里 3 部）。
          noted(VideoScrapePendingCause.providerUnavailable, 'AniDB banned'),
          // 成功作品的侧车写入失败：不带标记、不计 failedWorks。
          const SourceScrapeIssue(workTitle: 'ok', message: 'nfo write failed'),
        ],
      );
      expect(report.faults.map((SourceScrapeIssue i) => i.reason), <String>[
        'db exploded',
        'AniDB banned',
        'nfo write failed',
      ]);
      expect(report.faultedWorks, 4);
      expect(report.unidentifiedWorks, 1);
    });

    test('merge 之后分类不变', () {
      final SourceScrapeReport merged =
          SourceScrapeReport(
            sourceIds: const <int>[1],
            totalWorks: 1,
            failedWorks: 1,
            errors: <SourceScrapeIssue>[
              noted(VideoScrapePendingCause.notFound, '查无'),
            ],
          ).merge(
            SourceScrapeReport(
              sourceIds: const <int>[2],
              totalWorks: 1,
              failedWorks: 1,
              errors: <SourceScrapeIssue>[
                noted(VideoScrapePendingCause.error, 'boom'),
              ],
            ),
          );
      expect(merged.faultedWorks, 1);
      expect(merged.unidentifiedWorks, 1);
    });

    test('AI 请求失败从 warnings 的 ai:failed 记录读', () {
      final SourceScrapeReport report = SourceScrapeReport(
        sourceIds: const <int>[1],
        totalWorks: 1,
        pendingConfirmations: 1,
        warnings: <SourceScrapeIssue>[
          SourceScrapeIssue(
            workTitle: 'w',
            message: encodeVideoScrapeAiFailedNote('timeout'),
          ),
          SourceScrapeIssue(
            workTitle: 'w',
            message: encodeVideoScrapeAiDeclinedNote(
              const AiVideoIdentityDecision(key: null, confidence: 0.2),
            ),
          ),
        ],
      );
      expect(report.aiFailures.single.reason, 'timeout');
      expect(report.faults, isEmpty, reason: '协调器把它记成待确认，不算错');
      expect(report.faultedWorks, 0);
    });
  });

  test('哈希字节进度只节流通知，阶段/作品变化立即通知，尾沿补上最后一条', () async {
    final _HashProgressRunner runner = _HashProgressRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);
    addTearDown(controller.dispose);
    final List<String?> seen = <String?>[];
    controller.addListener(() => seen.add(controller.progress.message));

    final Future<SourceScrapeReport> task = controller.scrapeSource(source(1));
    await runner.hashed.future;
    // ED2K 每读 1 MiB 一条：外壳页面监听这个 controller，不节流就是每条一次
    // 整棵保活 tab 树重建（刮削期间卡顿的主因）。
    final int afterBurst = seen.length;
    expect(afterBurst, lessThan(10), reason: '200 条只变文案的进度不能各发一次通知');
    await Future<void>.delayed(
      VideoSourceScrapeTaskController.progressMessageInterval * 2,
    );
    expect(controller.progress.message, 'bytes 199');
    expect(seen.last, 'bytes 199', reason: '尾沿必须补发最后一条，面板不会停在旧字节数');

    final int beforePhase = seen.length;
    runner.nextPhase.complete();
    await runner.phaseSent.future;
    expect(seen.length, beforePhase + 1, reason: '阶段切换不节流');
    expect(controller.progress.phase, VideoSourceScrapePhase.applying);

    runner.finish.complete();
    await task;
  });

  test('全部来源共用单批次锁，重复入口返回同一个任务', () async {
    final _BlockingRunner runner = _BlockingRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);

    final Future<SourceScrapeReport> first = controller.scrapeAllSources(
      <SourceLibraryRow>[source(1), source(2)],
    );
    final Future<SourceScrapeReport> duplicate = controller.scrapeSource(
      source(9),
    );
    expect(identical(first, duplicate), isTrue);
    expect(controller.isRunning, isTrue);

    runner.release();
    final SourceScrapeReport report = await first;
    expect(report.sourceIds, <int>[1, 2]);
    expect(runner.calls, <int>[1, 2]);
    expect(controller.progress.phase, VideoSourceScrapePhase.completed);
    expect(controller.isRunning, isFalse);
  });

  test('后台任务首次通知时已进入 busy，任务入口可立即显示', () async {
    final _BlockingRunner runner = _BlockingRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);
    final List<bool> busySnapshots = <bool>[];
    controller.addListener(() => busySnapshots.add(controller.isBusy));

    final Future<SourceScrapeReport> future = controller.scrapeSource(
      source(1),
    );
    expect(busySnapshots, isNotEmpty);
    expect(busySnapshots.first, isTrue);

    runner.release();
    await future;
  });

  test('取消在作品边界生效并返回 cancelled 摘要', () async {
    final _BlockingRunner runner = _BlockingRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);
    final Future<SourceScrapeReport> future = controller.scrapeSource(
      source(1),
    );
    controller.cancel();
    runner.release();
    final SourceScrapeReport report = await future;
    expect(report.cancelled, isTrue);
    expect(controller.progress.phase, VideoSourceScrapePhase.cancelled);
  });

  test('来源扫描与联网刮削双向互斥', () async {
    final _BlockingRunner runner = _BlockingRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);
    final Completer<void> scanGate = Completer<void>();

    final Future<void> scan = controller.runSourceScan<void>(
      1,
      () => scanGate.future,
    );
    expect(controller.isScanning, isTrue);
    expect(controller.scanningSourceId, 1);
    await expectLater(
      controller.scrapeSource(source(1)),
      throwsA(isA<StateError>()),
    );
    scanGate.complete();
    await scan;

    final Future<SourceScrapeReport> scrape = controller.scrapeSource(
      source(1),
    );
    expect(controller.isRunning, isTrue);
    await expectLater(
      controller.runSourceScan<void>(2, () async {}),
      throwsA(isA<StateError>()),
    );
    runner.release();
    await scrape;
    expect(controller.isBusy, isFalse);
  });

  // 拍板台 design-nmv-fyi-tail ②：首页手动刮削发起前同步判定，挡回时只出一条提示。
  // startBlocker 的结论必须与随后 scrapeSource 的结局一致（同为挡回、同一种错误）。
  test('startBlocker 与 scrapeSource 的同步结局一致：清理中 / 扫描中 / 空闲 / 已有批次', () async {
    final _BlockingRunner runner = _BlockingRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);
    addTearDown(controller.dispose);

    final VideoScrapeOperationLease maintenance =
        VideoScrapeOperationGate.tryEnterMaintenance()!;
    expect(VideoScrapeOperationGate.isMaintenanceActive, isTrue);
    expect(controller.startBlocker(), isA<VideoScrapeMaintenanceActiveError>());
    await expectLater(
      controller.scrapeSource(source(1)),
      throwsA(isA<VideoScrapeMaintenanceActiveError>()),
    );
    maintenance.release();
    expect(VideoScrapeOperationGate.isMaintenanceActive, isFalse);

    final Completer<void> scanGate = Completer<void>();
    final Future<void> scan = controller.runSourceScan<void>(
      1,
      () => scanGate.future,
    );
    expect(controller.startBlocker(), isA<VideoSourceScanInProgressError>());
    await expectLater(
      controller.scrapeSource(source(1)),
      throwsA(isA<VideoSourceScanInProgressError>()),
    );
    scanGate.complete();
    await scan;

    expect(controller.startBlocker(), isNull);
    final Future<SourceScrapeReport> scrape = controller.scrapeSource(
      source(1),
    );
    // 已有批次在跑：再发起是接到它上面，不算挡回。
    expect(controller.startBlocker(), isNull);
    expect(identical(controller.scrapeSource(source(2)), scrape), isTrue);
    runner.release();
    await scrape;
  });

  test('全部来源向每次来源刮削传递同一个批次上下文', () async {
    final _BlockingRunner runner = _BlockingRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);

    final Future<SourceScrapeReport> future = controller.scrapeAllSources(
      <SourceLibraryRow>[source(1), source(2), source(3)],
    );
    runner.release();
    await future;

    expect(runner.batchContexts, hasLength(3));
    expect(runner.batchContexts, everyElement(isNotNull));
    expect(
      runner.batchContexts.skip(1),
      everyElement(same(runner.batchContexts.first)),
    );
  });

  test('interactive 歧义确认会挂起任务，确认候选后继续完成', () async {
    final _ConfirmationRunner runner = _ConfirmationRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);

    final Future<SourceScrapeReport> future = controller.scrapeSource(
      source(1),
      interactive: true,
    );
    expect(controller.isRunning, isTrue);
    expect(controller.pendingConfirmation, same(runner.confirmation));
    expect(controller.progress.confirmation, same(runner.confirmation));
    bool completed = false;
    future.whenComplete(() => completed = true);
    await Future<void>.delayed(Duration.zero);
    expect(completed, isFalse);

    controller.confirmPending(runner.candidate);
    final SourceScrapeReport report = await future;

    expect(runner.selected, same(runner.candidate));
    expect(report.succeededWorks, 1);
    expect(controller.pendingConfirmation, isNull);
    expect(controller.progress.phase, VideoSourceScrapePhase.completed);
  });

  // ── 手动指定作品的排队语义（早先第二条请求直接被拒，UI 只好把整屏按钮灰掉）──

  test(
    'same titles retain separate stable identities through the queue',
    () async {
      final _ManualRunner runner = _ManualRunner();
      final VideoSourceScrapeTaskController controller =
          VideoSourceScrapeTaskController(runner);
      addTearDown(controller.dispose);
      final Future<SourceScrapeReport> first = controller
          .rescrapeWorkWithLookup(
            source: source(1),
            workTitle: 'same',
            workStableKey: 'book:a',
            lookup: _lookup('1'),
          );
      expect(
        controller.isManualRequestPending(
          sourceId: 1,
          workTitle: 'same',
          workStableKey: 'book:b',
        ),
        isFalse,
      );
      final Future<SourceScrapeReport> second = controller
          .rescrapeWorkWithLookup(
            source: source(1),
            workTitle: 'same',
            workStableKey: 'book:b',
            lookup: _lookup('2'),
          );
      expect(controller.queuedManualRequests.single.workStableKey, 'book:b');
      runner.release('same');
      await first;
      await second;
      expect(runner.stableKeys, <String?>['book:a', 'book:b']);
    },
  );

  test('连续提交的手动重刮按提交顺序串行执行，不再拒绝第二条', () async {
    final _ManualRunner runner = _ManualRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);

    final Future<SourceScrapeReport> first = controller.rescrapeWorkWithLookup(
      source: source(1),
      workTitle: 'work-a',
      lookup: _lookup('1'),
    );
    final Future<SourceScrapeReport> second = controller.rescrapeWorkWithLookup(
      source: source(1),
      workTitle: 'work-b',
      lookup: _lookup('2'),
    );
    final Future<SourceScrapeReport> third = controller.rescrapeWorkWithLookup(
      source: source(1),
      workTitle: 'work-c',
      lookup: _lookup('3'),
    );

    // 第一条立刻占门，其余两条排队——而不是像以前那样抛 StateError。
    await pumpEventQueue();
    expect(runner.started, <String>['work-a']);
    expect(controller.queuedManualRequestCount, 2);
    expect(controller.activeManualRequest?.workTitle, 'work-a');
    expect(
      controller.isManualRequestPending(sourceId: 1, workTitle: 'work-c'),
      isTrue,
    );
    expect(
      controller.isManualRequestPending(sourceId: 1, workTitle: 'work-z'),
      isFalse,
    );
    expect(
      controller.isManualRequestPending(sourceId: 2, workTitle: 'work-c'),
      isFalse,
      reason: '队列身份含来源 id，不同来源的同名作品不能互相冒认',
    );

    runner.release('work-a');
    expect(await first, isA<SourceScrapeReport>());
    await pumpEventQueue();
    expect(runner.started, <String>['work-a', 'work-b']);
    expect(controller.queuedManualRequestCount, 1);

    runner.release('work-b');
    await second;
    await pumpEventQueue();
    expect(runner.started, <String>['work-a', 'work-b', 'work-c']);

    runner.release('work-c');
    await third;
    expect(controller.isBusy, isFalse);
    expect(controller.queuedManualRequestCount, 0);
    expect(controller.activeManualRequest, isNull);
  });

  test('每条手动重刮的 Future 拿到的是它自己那一条的报告', () async {
    final _ManualRunner runner = _ManualRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);

    final Future<SourceScrapeReport> first = controller.rescrapeWorkWithLookup(
      source: source(1),
      workTitle: 'work-a',
      lookup: _lookup('1'),
    );
    final Future<SourceScrapeReport> second = controller.rescrapeWorkWithLookup(
      source: source(2),
      workTitle: 'work-b',
      lookup: _lookup('2'),
    );

    await pumpEventQueue();
    runner.release('work-a');
    runner.release('work-b');

    expect((await first).sourceIds, <int>[1]);
    expect((await second).sourceIds, <int>[2]);
  });

  test('批次占门期间提交的手动重刮排队，批次结束后自动接棒', () async {
    final _ManualRunner runner = _ManualRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);

    final Future<SourceScrapeReport> batch = controller.scrapeSource(source(1));
    expect(controller.isRunning, isTrue);

    final Future<SourceScrapeReport> manual = controller.rescrapeWorkWithLookup(
      source: source(1),
      workTitle: 'work-a',
      lookup: _lookup('1'),
    );
    await pumpEventQueue();
    expect(runner.started, isEmpty, reason: '批次还占着门，手动请求必须等');
    expect(controller.queuedManualRequestCount, 1);

    runner.releaseBatch();
    await batch;
    await pumpEventQueue();
    expect(runner.started, <String>['work-a'], reason: '门一空就接棒，不该等到下一次用户交互');

    runner.release('work-a');
    await manual;
    expect(controller.isBusy, isFalse);
  });

  test('排队的重刮按提交它的那次调用核对；交给外部 AI 判断的项从控制器取', () async {
    final _ManualRunner runner = _ManualRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);
    AiCallContext external(AiRoute route) => AiCallContext(
      origin: CtlCallOrigin.cli,
      routes: <String, AiRoute>{'videoIdentify': route},
    );
    Future<SourceScrapeReport> submit(AiCallContext? context, String title) =>
        AiCallContext.runIn(
          context,
          () => controller.rescrapeWorkWithLookup(
            source: source(1),
            workTitle: title,
            lookup: _lookup(title),
          ),
        );

    // 外部 AI 的在先、app 里点的在后：后者不能沾上前者的选择，反过来也一样。
    final List<Future<SourceScrapeReport>> all = <Future<SourceScrapeReport>>[
      submit(external(AiRoute.agent), 'a'),
      submit(null, 'b'),
      submit(external(AiRoute.api), 'c'),
    ];
    for (final String title in <String>['a', 'b', 'c']) {
      runner.release(title);
    }
    await Future.wait(all);
    expect(runner.permissions, <AiPermission>[
      AiPermission.agent,
      AiPermission.unrestricted,
      AiPermission.api,
    ]);
    expect(
      <String>[
        for (final AiPendingLog log in controller.aiPending)
          for (final AiPendingItem item in log.items) item.question,
      ],
      <String>['a'],
    );
  });

  test('取消会作废还没开始的手动重刮，而不是让它们随后自己跑起来', () async {
    final _ManualRunner runner = _ManualRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);

    final Future<SourceScrapeReport> first = controller.rescrapeWorkWithLookup(
      source: source(1),
      workTitle: 'work-a',
      lookup: _lookup('1'),
    );
    final Future<SourceScrapeReport> queued = controller.rescrapeWorkWithLookup(
      source: source(1),
      workTitle: 'work-b',
      lookup: _lookup('2'),
    );
    await pumpEventQueue();
    expect(controller.queuedManualRequestCount, 1);

    controller.cancel();
    await expectLater(queued, throwsA(isA<VideoSourceScrapeCancelled>()));
    expect(controller.queuedManualRequestCount, 0);

    runner.release('work-a');
    await first.then<void>((_) {}, onError: (_, __) {});
    await pumpEventQueue();
    expect(runner.started, <String>['work-a'], reason: '被取消的那条永远不该开跑');
  });

  test('控制器释放时挂着的手动重刮以错误结束，不会永远等下去', () async {
    final _ManualRunner runner = _ManualRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);

    unawaited(
      controller
          .rescrapeWorkWithLookup(
            source: source(1),
            workTitle: 'work-a',
            lookup: _lookup('1'),
          )
          .then<void>((_) {}, onError: (_, __) {}),
    );
    final Future<SourceScrapeReport> queued = controller.rescrapeWorkWithLookup(
      source: source(1),
      workTitle: 'work-b',
      lookup: _lookup('2'),
    );
    await pumpEventQueue();

    controller.dispose();
    await expectLater(queued, throwsA(isA<StateError>()));
  });

  test('撤回中间的排队请求保留当前与后续任务', () async {
    final _ManualRunner runner = _ManualRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);
    addTearDown(controller.dispose);
    final Future<SourceScrapeReport> first = controller.rescrapeWorkWithLookup(
      source: source(1),
      workTitle: 'first',
      lookup: _lookup('1'),
    );
    final Future<SourceScrapeReport> removed = controller
        .rescrapeWorkWithLookup(
          source: source(1),
          workTitle: 'removed',
          lookup: _lookup('2'),
        );
    final Future<SourceScrapeReport> last = controller.rescrapeWorkWithLookup(
      source: source(1),
      workTitle: 'last',
      lookup: _lookup('3'),
    );
    final Future<void> cancelled = expectLater(
      removed,
      throwsA(isA<VideoSourceScrapeCancelled>()),
    );
    final VideoSourceScrapeManualRequest request =
        controller.queuedManualRequests.first;
    expect(controller.cancelQueuedManualRequest(request), isTrue);
    await cancelled;
    expect(controller.cancelQueuedManualRequest(request), isFalse);
    expect(controller.queuedManualRequests.single.workTitle, 'last');
    expect(
      controller.cancelQueuedManualRequest(controller.activeManualRequest!),
      isFalse,
    );
    runner.release('first');
    await first;
    await pumpEventQueue();
    expect(runner.started, <String>['first', 'last']);
    runner.release('last');
    await last;
    expect(controller.queuedManualRequests, isEmpty);
  });

  test('取消正在执行的手动任务发布 cancelled 而不是 failed', () async {
    final _ManualRunner runner = _ManualRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);
    addTearDown(controller.dispose);
    final Future<SourceScrapeReport> active = controller.rescrapeWorkWithLookup(
      source: source(1),
      workTitle: 'active',
      lookup: _lookup('1'),
    );
    controller.cancel();
    runner.release('active');
    expect((await active).cancelled, isTrue);
    expect(controller.progress.phase, VideoSourceScrapePhase.cancelled);
    expect(controller.isBusy, isFalse);
  });

  test('runner 不支持手动绑定时立即报错，不进队列', () async {
    final _BlockingRunner runner = _BlockingRunner();
    final VideoSourceScrapeTaskController controller =
        VideoSourceScrapeTaskController(runner);

    await expectLater(
      controller.rescrapeWorkWithLookup(
        source: source(1),
        workTitle: 'work-a',
        lookup: _lookup('1'),
      ),
      throwsA(isA<StateError>()),
    );
    expect(controller.queuedManualRequestCount, 0);
    expect(controller.isBusy, isFalse);
  });
}

VideoMetadataLookup _lookup(String externalId) => VideoMetadataLookup(
  provider: VideoMetadataProviderKind.anidb,
  externalId: externalId,
  mediaKind: VideoMetadataMediaKind.tv,
);

/// 既是批次 runner 又支持手动绑定：手动重刮按 workTitle 单独开闸，
/// 这样测试能精确观察「谁开跑了、谁还在队列里」。
class _ManualRunner
    implements VideoSourceScrapeRunner, VideoSourceScrapeManualBinding {
  final List<String> started = <String>[];
  final List<AiPermission> permissions = <AiPermission>[];
  final List<String?> stableKeys = <String?>[];
  final Map<String, Completer<void>> _gates = <String, Completer<void>>{};
  final Completer<void> _batchGate = Completer<void>();

  void release(String workTitle) {
    final Completer<void> gate = _gates.putIfAbsent(
      workTitle,
      Completer<void>.new,
    );
    if (!gate.isCompleted) gate.complete();
  }

  void releaseBatch() {
    if (!_batchGate.isCompleted) _batchGate.complete();
  }

  @override
  Future<SourceScrapeReport> scrapeSource(
    SourceLibraryRow source, {
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
    VideoSourceScrapeConfirmationCallback? onConfirmation,
    VideoSourceScrapeBatchContext? batchContext,
    List<VideoSourceScrapeWork>? plannedWorks,
    String runScope = 'source',
  }) async {
    await _batchGate.future;
    cancellationToken.throwIfCancelled();
    return SourceScrapeReport(
      sourceIds: <int>[source.id],
      totalWorks: 1,
      succeededWorks: 1,
    );
  }

  @override
  Future<List<VideoSourceScrapeConfirmationCandidate>> searchManualCandidates({
    SourceLibraryRow? source,
    required String workTitle,
    String? workStableKey,
    required String query,
    VideoMetadataProviderKind? provider,
    VideoMetadataMediaKind? mediaKind,
  }) async => const <VideoSourceScrapeConfirmationCandidate>[];

  @override
  Future<VideoMetadataWork?> fetchWorkForLookup(VideoMetadataLookup lookup) =>
      Future<VideoMetadataWork?>.value(null);

  @override
  Future<SourceScrapeReport> rescrapeWorkWithLookup({
    required SourceLibraryRow source,
    required String workTitle,
    String? workStableKey,
    required VideoMetadataLookup lookup,
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
  }) async {
    started.add(workTitle);
    final AiPermission permission = AiCallContext.permissionFor(
      'videoIdentify',
    );
    permissions.add(permission);
    if (permission == AiPermission.agent) {
      AiCallContext.current!.handOver(
        AiPendingItem(
          feature: 'videoIdentify',
          question: workTitle,
          input: const <String, Object?>{},
          writeBack: const <Map<String, Object?>>[],
        ),
      );
    }
    stableKeys.add(workStableKey);
    await _gates.putIfAbsent(workTitle, Completer<void>.new).future;
    cancellationToken.throwIfCancelled();
    return SourceScrapeReport(
      sourceIds: <int>[source.id],
      totalWorks: 1,
      succeededWorks: 1,
    );
  }
}

class _HashProgressRunner implements VideoSourceScrapeRunner {
  final Completer<void> hashed = Completer<void>();
  final Completer<void> nextPhase = Completer<void>();
  final Completer<void> phaseSent = Completer<void>();
  final Completer<void> finish = Completer<void>();

  @override
  Future<SourceScrapeReport> scrapeSource(
    SourceLibraryRow source, {
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
    VideoSourceScrapeConfirmationCallback? onConfirmation,
    VideoSourceScrapeBatchContext? batchContext,
    List<VideoSourceScrapeWork>? plannedWorks,
    String runScope = 'source',
  }) async {
    for (int i = 0; i < 200; i++) {
      onProgress(
        VideoSourceScrapeProgress(
          phase: VideoSourceScrapePhase.recognizing,
          sourceId: source.id,
          currentWorkTitle: 'Show',
          total: 1,
          message: 'bytes $i',
        ),
      );
    }
    hashed.complete();
    await nextPhase.future;
    onProgress(
      VideoSourceScrapeProgress(
        phase: VideoSourceScrapePhase.applying,
        sourceId: source.id,
        currentWorkTitle: 'Show',
        total: 1,
      ),
    );
    phaseSent.complete();
    await finish.future;
    return SourceScrapeReport(sourceIds: <int>[source.id]);
  }
}

class _BlockingRunner implements VideoSourceScrapeRunner {
  final Completer<void> _gate = Completer<void>();
  final List<int> calls = <int>[];
  final List<VideoSourceScrapeBatchContext?> batchContexts =
      <VideoSourceScrapeBatchContext?>[];

  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  Future<SourceScrapeReport> scrapeSource(
    SourceLibraryRow source, {
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
    VideoSourceScrapeConfirmationCallback? onConfirmation,
    VideoSourceScrapeBatchContext? batchContext,
    List<VideoSourceScrapeWork>? plannedWorks,
    String runScope = 'source',
  }) async {
    calls.add(source.id);
    batchContexts.add(batchContext);
    await _gate.future;
    cancellationToken.throwIfCancelled();
    onProgress(
      VideoSourceScrapeProgress(
        phase: VideoSourceScrapePhase.applying,
        sourceId: source.id,
      ),
    );
    return SourceScrapeReport(
      sourceIds: <int>[source.id],
      totalWorks: 1,
      succeededWorks: 1,
    );
  }
}

class _ConfirmationRunner implements VideoSourceScrapeRunner {
  _ConfirmationRunner()
    : candidate = VideoSourceScrapeConfirmationCandidate(
        lookup: const VideoMetadataLookup(
          provider: VideoMetadataProviderKind.tmdb,
          externalId: '42',
          mediaKind: VideoMetadataMediaKind.movie,
        ),
        work: VideoMetadataWork(
          provider: VideoMetadataProviderKind.tmdb,
          kind: VideoMetadataMediaKind.movie,
          title: 'Confirmed movie',
          ids: const <VideoMetadataId>[
            VideoMetadataId(type: 'tmdb', value: '42'),
          ],
        ),
      );

  final VideoSourceScrapeConfirmationCandidate candidate;
  VideoSourceScrapeConfirmationCandidate? selected;
  late VideoSourceScrapeConfirmation confirmation;

  @override
  Future<SourceScrapeReport> scrapeSource(
    SourceLibraryRow source, {
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
    VideoSourceScrapeConfirmationCallback? onConfirmation,
    VideoSourceScrapeBatchContext? batchContext,
    List<VideoSourceScrapeWork>? plannedWorks,
    String runScope = 'source',
  }) async {
    confirmation = VideoSourceScrapeConfirmation(
      sourceId: source.id,
      sourceLabel: source.label,
      localWorkTitle: 'Ambiguous movie',
      candidates: <VideoSourceScrapeConfirmationCandidate>[candidate],
    );
    selected = await onConfirmation!(confirmation);
    cancellationToken.throwIfCancelled();
    return SourceScrapeReport(
      sourceIds: <int>[source.id],
      totalWorks: 1,
      succeededWorks: selected == null ? 0 : 1,
      pendingConfirmations: selected == null ? 1 : 0,
    );
  }
}
