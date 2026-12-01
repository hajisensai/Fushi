import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:test/test.dart';

/// v183 宿主文件步骤执行器（设计 §2.5）：账本认领与改库同一事务；已完成的步骤只重跑
/// `finish`；提交后崩溃重开时不重复改库；步骤清单必须与 [V183HostStepId.on] 一致。
void main() {
  late FushiDatabase db;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() => db.close());

  Future<String?> ledgerKind(String id) async =>
      (await db
              .customSelect(
                'SELECT kind FROM schema_migration_segments WHERE segment_id = ?',
                variables: <Variable<Object>>[Variable<String>(id)],
              )
              .getSingleOrNull())
          ?.read<String>('kind');

  HostStepRunner serverRunner(
    HostStep step, {
    MigrationFaultInjector? faults,
  }) => HostStepRunner(
    db: db,
    side: HostStepSide.server,
    steps: <HostStep>[step],
    faults: faults,
  );

  test('首次执行 prepare → apply → finish 并记 kind=host；再跑只 finish', () async {
    final _RecordingStep step = _RecordingStep(V183HostStepId.d2LayoutServer);
    final HostStepReport first = await serverRunner(step).run();
    expect(first.applied, <V183HostStepId>[V183HostStepId.d2LayoutServer]);
    expect(step.calls, <String>['prepare', 'apply', 'finish']);
    expect(await ledgerKind('d2/layout_server'), 'host');

    step.calls.clear();
    final HostStepReport second = await serverRunner(step).run();
    expect(second.alreadyDone, <V183HostStepId>[V183HostStepId.d2LayoutServer]);
    expect(second.applied, isEmpty);
    expect(step.calls, <String>['finish']);
  });

  test('提交后、finish 前崩溃：重开不再 apply，只补 finish', () async {
    final _RecordingStep step = _RecordingStep(V183HostStepId.d2LayoutServer);
    // 执行器按步骤隔离失败：模拟的崩溃进 report.failed，不往外抛。
    final HostStepReport crashed = await serverRunner(
      step,
      faults: _CrashAt(MigrationFaultPoint.hostStepAfterCommit),
    ).run();
    expect(crashed.failed.single.error, isStateError);
    expect(step.calls, <String>['prepare', 'apply']);
    step.calls.clear();
    await serverRunner(step).run();
    expect(step.calls, <String>['finish']);
  });

  test('apply 抛错：账本行随事务回滚，下次重跑整步', () async {
    final _RecordingStep failing = _RecordingStep(
      V183HostStepId.d2LayoutServer,
      failApply: true,
    );
    final HostStepReport failed = await serverRunner(failing).run();
    expect(failed.failed.single.step, V183HostStepId.d2LayoutServer);
    expect(failed.failed.single.error, isStateError);
    expect(await ledgerKind('d2/layout_server'), isNull);

    final _RecordingStep retry = _RecordingStep(V183HostStepId.d2LayoutServer);
    await serverRunner(retry).run();
    expect(retry.calls, <String>['prepare', 'apply', 'finish']);
  });

  test('未实现的步骤跳过、不记账', () async {
    final HostStepRunner runner = serverRunner(
      const PendingHostStep(V183HostStepId.d2LayoutServer),
    );
    final HostStepReport report = await runner.run();
    expect(report.pending, <V183HostStepId>[V183HostStepId.d2LayoutServer]);
    expect(await ledgerKind('d2/layout_server'), isNull);
  });

  test('未实现的宿主步骤进升级门的拒绝清单（与 PendingSegment 同一判据）', () {
    for (final V183HostStepId step in V183HostStepId.values) {
      expect(
        pendingV183Segments().contains('${step.id} (${step.owner})'),
        !step.implemented,
        reason: step.id,
      );
    }
  });

  group('生产上下文：步骤清单的实现位必须与 V183HostStepId.implemented 一致', () {
    late FushiDatabase prodDb;

    setUp(() {
      prodDb = FushiDatabase.forTesting(
        NativeDatabase.memory(),
        hostContext: DatabaseHostContext.forTests(
          allowPendingV183Segments: false,
        ),
      );
    });

    tearDown(() => prodDb.close());

    HostStepRunner prodRunner(HostStep step) => HostStepRunner(
      db: prodDb,
      side: HostStepSide.server,
      steps: <HostStep>[step],
    );

    test('一致时照常构造；新装库上的 PendingHostStep 跳过、不记账', () async {
      final HostStep step = V183HostStepId.d2LayoutServer.implemented
          ? _RecordingStep(V183HostStepId.d2LayoutServer)
          : const PendingHostStep(V183HostStepId.d2LayoutServer);
      final HostStepReport report = await prodRunner(step).run();
      if (step is PendingHostStep) {
        expect(report.pending, <V183HostStepId>[V183HostStepId.d2LayoutServer]);
      }
    });

    test('不一致时构造期抛 StateError', () {
      final HostStep mismatched = V183HostStepId.d2LayoutServer.implemented
          ? const PendingHostStep(V183HostStepId.d2LayoutServer)
          : _RecordingStep(V183HostStepId.d2LayoutServer);
      expect(() => prodRunner(mismatched), throwsStateError);
    });
  });

  group('checkHostStepsMatchRegistry（静态守卫与生产构造共用的唯一核对）', () {
    HostStep mismatched() => V183HostStepId.d2LayoutServer.implemented
        ? const PendingHostStep(V183HostStepId.d2LayoutServer)
        : _RecordingStep(V183HostStepId.d2LayoutServer);

    test('登记已实现而清单还是 PendingHostStep，或反过来：抛 StateError', () {
      expect(
        () => checkHostStepsMatchRegistry(HostStepSide.server, <HostStep>[
          mismatched(),
        ]),
        throwsStateError,
      );
    });

    test('覆盖不全先按 ArgumentError 报', () {
      expect(
        () => checkHostStepsMatchRegistry(
          HostStepSide.server,
          const <HostStep>[],
        ),
        throwsArgumentError,
      );
    });

    test('测试上下文（放行未实现段）构造时只核覆盖、不核实现位', () {
      expect(() => serverRunner(mismatched()), returnsNormally);
    });
  });

  test('步骤清单漏项 / 错宿主 / 顺序不对在构造期抛', () {
    expect(
      () => HostStepRunner(
        db: db,
        side: HostStepSide.server,
        steps: const <HostStep>[],
      ),
      throwsArgumentError,
    );
    expect(
      () => HostStepRunner(
        db: db,
        side: HostStepSide.app,
        steps: const <HostStep>[PendingHostStep(V183HostStepId.d2LayoutServer)],
      ),
      throwsArgumentError,
    );
    expect(
      () => HostStepRunner(
        db: db,
        side: HostStepSide.app,
        steps: const <HostStep>[
          PendingHostStep(V183HostStepId.m2LnreaderImport),
          PendingHostStep(V183HostStepId.d2LayoutApp),
          PendingHostStep(V183HostStepId.n1LegacyPlansFinal),
        ],
      ),
      throwsArgumentError,
    );
  });
}

final class _RecordingStep extends FileHostStep {
  _RecordingStep(super.id, {this.failApply = false});

  final bool failApply;
  final List<String> calls = <String>[];

  @override
  Future<void> prepare() async => calls.add('prepare');

  @override
  Future<Map<String, Object?>> apply(FushiDatabase db) async {
    calls.add('apply');
    if (failApply) throw StateError('apply failed');
    return <String, Object?>{'moved': 1};
  }

  @override
  Future<void> finish() async => calls.add('finish');
}

final class _CrashAt implements MigrationFaultInjector {
  _CrashAt(this.point);

  final MigrationFaultPoint point;

  @override
  void reached(MigrationFaultPoint point, String stepId, {String? label}) {
    if (point == this.point) throw StateError('injected crash');
  }
}
