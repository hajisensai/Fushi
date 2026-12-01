/// 宿主文件步骤执行器（第 3 批 P0，设计 §2.5「宿主文件步骤」）。
///
/// 有些 v183 改动动的是磁盘文件而不只是库（`local_audio_*.db` 收拢、服务端词典目录搬迁、
/// LNReader `state.json` 入库、旧 JSON 下载计划最后导入一次）。它们在开库成功后、任何
/// 媒体服务启动前由宿主的启动任务表执行；app 与服务端共用本执行器，完成情况记在同一张
/// 段账本 `schema_migration_segments`（`kind = host`）。
///
/// 崩溃纪律（沿用 `android_stray_library_merge.dart` 文件头的顺序）：
///
/// 1. [FileHostStep.prepare]：复制成目标旁的暂存件（覆盖写，幂等，可重复跑）。
/// 2. 一个库事务：认领账本行 + [FileHostStep.apply] 改对应的库值，一起提交。
/// 3. [FileHostStep.promoteStaged]：把暂存件转正（只动暂存件 / 目标，不碰源）。
/// 4. [FileHostStep.removeSource]：删源 / 改名留档。
///
/// 收尾拆成 3、4 两个方法、由执行器依次调，是为了让「转正之后、删源之前」成为执行器
/// 拥有的崩溃点（[MigrationFaultPoint.hostStepBeforeSourceDelete]，设计 §7.4「复制后 /
/// 库提交后 / 删源前各杀一次」）：收尾若是一个方法，两步之间的崩溃谁都注入不到，「删源
/// 依赖暂存件还在」这类写法（转正后暂存件没了，重入时就再也不删源）测不出来。
///
/// 第 1 步之后崩溃：源还在、账本没写，下次启动整步重做。第 2 步之后、第 3 或第 4 步之前
/// 崩溃：账本已写但收尾没做完——执行器对**每个已完成的步骤**每次启动都再依次调一次
/// [FileHostStep.promoteStaged] 与 [FileHostStep.removeSource]，所以收尾不会永远停在半截。
/// 这要求两者都幂等（没有可转正的暂存件、源已不在就什么都不做），且**互不以对方的结果为
/// 前提**：[FileHostStep.removeSource] 不得看暂存件在不在、不得依赖本实例里
/// [FileHostStep.promoteStaged] 留下的状态——重入时转正早已做完，它看到的只有盘上的现状。
///
/// 失败策略（M2b 起）：每个 [FileHostStep] 用 [FileHostStep.failurePolicy] 声明自己
/// 失败时怎么办，执行器只按声明分流，不替步骤猜：
///
/// * [HostStepFailurePolicy.abortStartup]（默认）：失败原样抛出 [HostStepRunner.run]，宿主
///   中止启动，下次启动整步重做。没有消费端能在原地补救的步骤（布局搬迁等）都该是它。
/// * [HostStepFailurePolicy.retryByConsumer]：只有 [Exception]（读旧文件 IO 出错等可重试
///   的失败）被收进 [HostStepReport.failed]，其余步骤照常跑；该步骤的消费端（如 LNReader
///   面）据「账本没写」显示类型化的失败，并经 [HostStepRunner.runStep] 在原地重跑**同一个**
///   步骤实例——启动表与消费端的重试走同一个执行器、同一份崩溃纪律，不另开导入通道；同一
///   步骤的并发调用合并成一次。
///
/// [Error]（编程错误：状态机用错、类型错、模拟崩溃）不论策略一律原样上抛，不当成可重试的
/// 失败吞掉。
library;

import 'dart:convert';

import 'package:fushi_core/fushi_core.dart';

/// 一个宿主文件步骤的实现位。
sealed class HostStep {
  const HostStep(this.id);

  /// 哪个步骤。
  final V183HostStepId id;
}

/// 还没实现的步骤：执行器跳过、不记账本，实现 PR 换成 [FileHostStep]，并把
/// [V183HostStepId.implemented] 改成 true。
///
/// 半套迁移靠升级门拦：[V183HostStepId.implemented] 为 false 的步骤一个不剩之前，生产
/// 上下文拒绝把 182 库升上来（`pendingV183Segments`，与 `PendingSegment` 同一判据），所以
/// 生产里执行器只会在**新装库**上遇到它——新库没有旧文件可搬，跳过无损。
final class PendingHostStep extends HostStep {
  /// 见字段。
  const PendingHostStep(super.id);
}

/// 一个 [FileHostStep] 失败时执行器怎么办（见库文档「失败策略」）。
enum HostStepFailurePolicy {
  /// 失败原样抛出、宿主中止启动（下次启动整步重做）。
  abortStartup,

  /// [Exception] 收进 [HostStepReport.failed]、其余步骤照常跑；由该步骤的消费端经
  /// [HostStepRunner.runStep] 重试。只有真有这样一个消费端的步骤才能声明它。
  retryByConsumer,
}

/// 已实现的步骤（崩溃纪律见库文档）。
abstract base class FileHostStep extends HostStep {
  /// 见字段。
  const FileHostStep(super.id);

  /// 失败策略（见库文档）。默认 [HostStepFailurePolicy.abortStartup]：只有有消费端在原地
  /// 重试的步骤才覆写成 [HostStepFailurePolicy.retryByConsumer]。
  HostStepFailurePolicy get failurePolicy => HostStepFailurePolicy.abortStartup;

  /// 第 1 步：复制成目标旁的暂存件。必须幂等（覆盖写），可重复跑；不得改库。
  Future<void> prepare();

  /// 第 2 步：在执行器开的库事务里改值（账本行已在同一事务里认领）。返回的诊断计数
  /// （搬了什么、从哪到哪）写进账本 `detail_json`，回滚说明按它反向搬。
  Future<Map<String, Object?>> apply(FushiDatabase db);

  /// 第 3 步：把暂存件转正（只动暂存件与目标，不碰源）。必须幂等：已完成的步骤每次启动
  /// 都会再调，暂存件不在（已转正，或本步骤没有暂存件）就什么都不做。
  Future<void> promoteStaged();

  /// 第 4 步：删源 / 改名留档。必须幂等：已完成的步骤每次启动都会再调，源已不在就什么都
  /// 不做。**不得以 [promoteStaged] 的结果为前提**（不看暂存件在不在、不读本实例里转正时
  /// 留下的状态）：转正之后、删源之前崩溃时，重入的这一次转正什么都不做。
  Future<void> removeSource();
}

/// 单个步骤这次怎么结束的。
enum HostStepOutcome {
  /// 本次做完（账本行由本次认领）。
  applied,

  /// 之前已做完（或别的进程刚做完），本次只补跑了收尾。
  alreadyDone,
}

/// 一个失败的步骤（账本没写，下次 [HostStepRunner.run] / [HostStepRunner.runStep] 从头再跑）。
final class HostStepFailure {
  /// 见字段。
  const HostStepFailure(this.step, this.error, this.stackTrace);

  /// 哪个步骤。
  final V183HostStepId step;

  /// 抛出的错误（原样）。
  final Object error;

  /// 错误的栈。
  final StackTrace stackTrace;
}

/// 一次执行的结果。
final class HostStepReport {
  /// 见字段。
  const HostStepReport({
    required this.applied,
    required this.alreadyDone,
    required this.pending,
    required this.failed,
  });

  /// 本次做完的步骤。
  final List<V183HostStepId> applied;

  /// 之前已做完（本次只补跑了收尾）的步骤。
  final List<V183HostStepId> alreadyDone;

  /// 还没实现、被跳过的步骤。
  final List<V183HostStepId> pending;

  /// 本次失败、按 [HostStepFailurePolicy.retryByConsumer] 隔离下来的步骤（其余步骤照常
  /// 跑完）。宿主负责上报，消费端负责重试。
  final List<HostStepFailure> failed;
}

/// 核对宿主的步骤清单恰好覆盖 [side] 上的全部步骤、按 [V183HostStepId] 的顺序给出：
/// 漏一个、多一个、顺序不对都抛 [ArgumentError]。
void checkHostStepsCoverage(HostStepSide side, List<HostStep> steps) {
  final List<V183HostStepId> expected = V183HostStepId.on(side);
  final List<V183HostStepId> given = <V183HostStepId>[
    for (final HostStep step in steps) step.id,
  ];
  if (given.length != expected.length ||
      !Iterable<int>.generate(
        given.length,
      ).every((int i) => given[i] == expected[i])) {
    throw ArgumentError.value(
      given.map((V183HostStepId s) => s.id).toList(),
      'steps',
      'must be exactly ${expected.map((V183HostStepId s) => s.id).toList()} '
          'for ${side.name}',
    );
  }
}

/// 核对宿主的步骤清单与登记一致：先按 [checkHostStepsCoverage] 查覆盖与顺序，再要求每一步
/// [PendingHostStep] ⇔ [V183HostStepId.implemented] 为 false，不一致抛 [StateError]。
///
/// 升级门（`pendingV183Segments`）只看登记位、看不到清单里放的是哪种实现，所以「登记与
/// 清单一致」必须单独核对。这是唯一实现，两处共用：
///
/// * CI：app 与服务端各有一条静态守卫对 `kAppHostSteps` / `kServerHostSteps` 调它
///   （`fushi/test/storage/app_host_steps_registry_guard_test.dart`、
///   `packages/fushi_server/test/server_host_steps_registry_guard_test.dart`），不依赖
///   任何开库上下文——测试库默认放行未实现段，跳过了 [HostStepRunner] 的运行期核对。
/// * 运行期：[HostStepRunner] 在生产上下文里构造时再核一次（兜底，不是主防线）。
void checkHostStepsMatchRegistry(HostStepSide side, List<HostStep> steps) {
  checkHostStepsCoverage(side, steps);
  for (final HostStep step in steps) {
    if ((step is PendingHostStep) == step.id.implemented) {
      final String problem = step is PendingHostStep
          ? 'is still a PendingHostStep but V183HostStepId.implemented is true'
          : 'is implemented but V183HostStepId.implemented is false';
      throw StateError('host step ${step.id.id} $problem');
    }
  }
}

/// 宿主文件步骤执行器（见库文档）。
final class HostStepRunner {
  /// [steps] 必须恰好覆盖 [side] 上的全部步骤、按 [V183HostStepId] 的顺序给出
  /// （[checkHostStepsCoverage]），否则构造期抛 [ArgumentError]。
  ///
  /// 生产上下文（`db.hostContext.allowPendingV183Segments` 为 false）里还按
  /// [checkHostStepsMatchRegistry] 核对实现位与登记一致，否则构造期抛 [StateError]。
  /// 这只是兜底：清单与登记不一致的主防线是 CI 里的静态守卫（见
  /// [checkHostStepsMatchRegistry]）——测试开库默认放行未实现段，会跳过这里的核对；
  /// 而运行期才暴露时，登记已实现、清单还是 [PendingHostStep] 的那个方向已经让升级门
  /// 放行、库已升上 183，宿主步骤却在每次启动时失败。
  HostStepRunner({
    required this.db,
    required this.side,
    required List<HostStep> steps,
    this.faults,
  }) : steps = List<HostStep>.unmodifiable(steps) {
    if (db.hostContext.allowPendingV183Segments) {
      checkHostStepsCoverage(side, steps);
    } else {
      checkHostStepsMatchRegistry(side, steps);
    }
  }

  /// 开好的库（v183 已升级完）。
  final FushiDatabase db;

  /// 本宿主。
  final HostStepSide side;

  /// 实现位（按顺序）。
  final List<HostStep> steps;

  /// 仅测试：故障注入。
  final MigrationFaultInjector? faults;

  /// 正在跑的步骤：同一步骤的并发调用（启动表 + 消费端重试）合并成一次。
  final Map<V183HostStepId, Future<HostStepOutcome>> _inFlight =
      <V183HostStepId, Future<HostStepOutcome>>{};

  /// 按序执行全部步骤（见库文档的崩溃纪律与失败策略）。声明
  /// [HostStepFailurePolicy.retryByConsumer] 的步骤抛 [Exception] 时记进
  /// [HostStepReport.failed]；其余失败（[HostStepFailurePolicy.abortStartup] 的步骤、任何
  /// [Error]）原样抛出，后面的步骤不再跑。
  Future<HostStepReport> run() async {
    final List<V183HostStepId> applied = <V183HostStepId>[];
    final List<V183HostStepId> alreadyDone = <V183HostStepId>[];
    final List<V183HostStepId> pending = <V183HostStepId>[];
    final List<HostStepFailure> failed = <HostStepFailure>[];
    for (final HostStep step in steps) {
      switch (step) {
        case PendingHostStep():
          pending.add(step.id);
        case FileHostStep():
          try {
            switch (await _runShared(step)) {
              case HostStepOutcome.applied:
                applied.add(step.id);
              case HostStepOutcome.alreadyDone:
                alreadyDone.add(step.id);
            }
          } on Exception catch (error, stack) {
            if (step.failurePolicy != HostStepFailurePolicy.retryByConsumer) {
              rethrow;
            }
            failed.add(HostStepFailure(step.id, error, stack));
          }
      }
    }
    return HostStepReport(
      applied: applied,
      alreadyDone: alreadyDone,
      pending: pending,
      failed: failed,
    );
  }

  /// 只跑 [id] 这一步（消费端在步骤失败后的重试入口），失败**原样抛**。与 [run] 用
  /// 同一个步骤实例与同一份崩溃纪律；已完成时只补跑收尾。[id] 不属于本宿主抛
  /// [ArgumentError]，还没实现抛 [StateError]。
  Future<HostStepOutcome> runStep(V183HostStepId id) {
    for (final HostStep step in steps) {
      if (step.id != id) continue;
      return switch (step) {
        PendingHostStep() => Future<HostStepOutcome>.error(
          StateError('host step ${id.id} is not implemented (${id.owner})'),
        ),
        FileHostStep() => _runShared(step),
      };
    }
    return Future<HostStepOutcome>.error(
      ArgumentError.value(id.id, 'id', 'not a ${side.name} host step'),
    );
  }

  Future<HostStepOutcome> _runShared(FileHostStep step) =>
      _inFlight[step.id] ??= _runOne(step).whenComplete(() {
        // 块体、不返回值：`remove` 返回的正是本 future，交回 whenComplete 会让它
        // 等自己、永不完成。
        _inFlight.remove(step.id);
      });

  Future<HostStepOutcome> _runOne(FileHostStep step) async {
    if (await MigrationSegmentLedger.isRecorded(db, step.id.id)) {
      await _finish(step);
      return HostStepOutcome.alreadyDone;
    }
    await step.prepare();
    faults?.reached(MigrationFaultPoint.hostStepAfterPrepare, step.id.id);
    bool claimed = false;
    await db.transaction(() async {
      claimed = await MigrationSegmentLedger.claim(
        db,
        step.id.id,
        MigrationSegmentKind.host,
      );
      if (!claimed) return;
      final Map<String, Object?> detail = await step.apply(db);
      if (detail.isNotEmpty) {
        await MigrationSegmentLedger.writeDetail(
          db,
          step.id.id,
          jsonEncode(detail),
        );
      }
    });
    faults?.reached(MigrationFaultPoint.hostStepAfterCommit, step.id.id);
    await _finish(step);
    return claimed ? HostStepOutcome.applied : HostStepOutcome.alreadyDone;
  }

  /// 收尾（第 3、4 步）：首次完成与每次启动补跑走同一条路，中间是执行器拥有的崩溃点。
  Future<void> _finish(FileHostStep step) async {
    await step.promoteStaged();
    faults?.reached(MigrationFaultPoint.hostStepBeforeSourceDelete, step.id.id);
    await step.removeSource();
  }
}
