import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:test/test.dart';

/// 记录调用顺序、可按需失败的文件步骤。
final class _FakeStep extends FileHostStep {
  _FakeStep(
    super.id,
    this.log, {
    this.failurePolicy = HostStepFailurePolicy.retryByConsumer,
  });

  final List<String> log;

  @override
  final HostStepFailurePolicy failurePolicy;

  /// 要抛的 [Exception]（可重试的失败）。
  Exception? failPrepare;

  /// 要抛的 [Error]（编程错误）。
  Error? bugPrepare;
  Completer<void>? holdPrepare;
  int prepares = 0;

  @override
  Future<void> prepare() async {
    prepares++;
    log.add('${id.id}:prepare');
    final Completer<void>? hold = holdPrepare;
    if (hold != null) await hold.future;
    final Error? bug = bugPrepare;
    if (bug != null) throw bug;
    final Exception? error = failPrepare;
    if (error != null) throw error;
  }

  @override
  Future<Map<String, Object?>> apply(FushiDatabase db) async {
    log.add('${id.id}:apply');
    return <String, Object?>{'n': 1};
  }

  @override
  Future<void> promoteStaged() async => log.add('${id.id}:promote');

  @override
  Future<void> removeSource() async => log.add('${id.id}:removeSource');
}

void main() {
  late FushiDatabase db;
  late List<String> log;
  late _FakeStep d2;
  late _FakeStep m2;
  late _FakeStep n1;
  late HostStepRunner runner;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    log = <String>[];
    d2 = _FakeStep(V183HostStepId.d2LayoutApp, log);
    m2 = _FakeStep(V183HostStepId.m2LnreaderImport, log);
    n1 = _FakeStep(V183HostStepId.n1LegacyPlansFinal, log);
    runner = HostStepRunner(
      db: db,
      side: HostStepSide.app,
      steps: <HostStep>[d2, m2, n1],
    );
  });

  tearDown(() => db.close());

  test('一步失败不中断其它步骤：失败进 report.failed，账本不写', () async {
    final FileSystemException boom = FileSystemException('io');
    m2.failPrepare = boom;
    final HostStepReport report = await runner.run();
    expect(report.applied, <V183HostStepId>[
      V183HostStepId.d2LayoutApp,
      V183HostStepId.n1LegacyPlansFinal,
    ]);
    expect(report.failed, hasLength(1));
    expect(report.failed.single.step, V183HostStepId.m2LnreaderImport);
    expect(report.failed.single.error, same(boom));
    expect(
      await MigrationSegmentLedger.isRecorded(db, 'm2/lnreader_import'),
      isFalse,
    );
    expect(
      await MigrationSegmentLedger.isRecorded(db, 'n1/legacy_plans_final'),
      isTrue,
    );
  });

  test('Error（编程错误）不论策略一律原样抛出 run()，后面的步骤不跑', () async {
    final StateError bug = StateError('apply before prepare');
    m2.bugPrepare = bug;
    await expectLater(runner.run(), throwsA(same(bug)));
    expect(log, isNot(contains('n1/legacy_plans_final:prepare')));
  });

  test('abortStartup 步骤的 Exception 原样抛出 run()，后面的步骤不跑', () async {
    final _FakeStep abortingD2 = _FakeStep(
      V183HostStepId.d2LayoutApp,
      log,
      failurePolicy: HostStepFailurePolicy.abortStartup,
    );
    final FileSystemException boom = FileSystemException('io');
    abortingD2.failPrepare = boom;
    final HostStepRunner aborting = HostStepRunner(
      db: db,
      side: HostStepSide.app,
      steps: <HostStep>[abortingD2, m2, n1],
    );
    await expectLater(aborting.run(), throwsA(same(boom)));
    expect(log, <String>['d2/layout_app:prepare']);
  });

  test('runStep：失败原样抛；修好后单步重跑完成，再跑只补收尾', () async {
    final FileSystemException boom = FileSystemException('io');
    m2.failPrepare = boom;
    await runner.run();
    await expectLater(
      runner.runStep(V183HostStepId.m2LnreaderImport),
      throwsA(same(boom)),
    );

    m2.failPrepare = null;
    expect(
      await runner.runStep(V183HostStepId.m2LnreaderImport),
      HostStepOutcome.applied,
    );
    expect(
      await MigrationSegmentLedger.isRecorded(db, 'm2/lnreader_import'),
      isTrue,
    );
    log.clear();
    expect(
      await runner.runStep(V183HostStepId.m2LnreaderImport),
      HostStepOutcome.alreadyDone,
    );
    expect(log, <String>[
      'm2/lnreader_import:promote',
      'm2/lnreader_import:removeSource',
    ]);
  });

  test('同一步骤的并发调用（启动表 + 消费端重试）合并成一次', () async {
    m2.holdPrepare = Completer<void>();
    final Future<HostStepReport> startup = runner.run();
    // 让启动表跑到 m2 的 prepare 里挂住。
    await pumpEventQueue();
    final Future<HostStepOutcome> retry = runner.runStep(
      V183HostStepId.m2LnreaderImport,
    );
    m2.holdPrepare!.complete();
    final HostStepReport report = await startup;
    expect(await retry, HostStepOutcome.applied);
    expect(report.applied, contains(V183HostStepId.m2LnreaderImport));
    expect(m2.prepares, 1);
  });

  test('runStep：未实现的步骤抛 StateError，不属于本宿主的抛 ArgumentError', () async {
    final HostStepRunner partial = HostStepRunner(
      db: db,
      side: HostStepSide.app,
      steps: <HostStep>[
        const PendingHostStep(V183HostStepId.d2LayoutApp),
        m2,
        n1,
      ],
    );
    await expectLater(
      partial.runStep(V183HostStepId.d2LayoutApp),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      partial.runStep(V183HostStepId.d2LayoutServer),
      throwsA(isA<ArgumentError>()),
    );
  });
}
