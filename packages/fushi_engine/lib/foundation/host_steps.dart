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
/// 3. [FileHostStep.finish]：提交暂存件、删源 / 改名留档。
///
/// 第 1 步之后崩溃：源还在、账本没写，下次启动整步重做。第 2 步之后崩溃：账本已写但收尾
/// 没做——执行器对**每个已完成的步骤**每次启动都再调一次 [FileHostStep.finish]（它必须
/// 幂等：没有可提交的暂存件、源已不在就什么都不做），所以收尾不会永远停在半截。
///
/// 失败隔离（M2b 起）：各步骤动的是互不相干的文件，一步失败（读旧文件 IO 出错等）不拖住
/// 其它步骤——[HostStepRunner.run] 把它记进 [HostStepReport.failed] 接着跑下一步，交宿主
/// 上报。失败的步骤账本没写，它的消费端（如 LNReader 面）据此显示类型化的「状态读取失败」，
/// 并经 [HostStepRunner.runStep] 在原地重跑**同一个**步骤实例——启动表与消费端的重试走
/// 同一个执行器、同一份崩溃纪律，不另开导入通道；同一步骤的并发调用合并成一次。
library;

import 'dart:convert';

import 'package:fushi_core/fushi_core.dart';

/// 步骤跑在哪个宿主上。
enum HostStepSide {
  /// app 主进程。
  app,

  /// 无头服务端。
  server,
}

/// 第 3 批的宿主文件步骤 id（顺序即执行顺序，设计 §2.5 H1–H4）。账本 id = [id]。
enum V183HostStepId {
  /// `<support>/local_audio_<时间戳>.db` → `<support>/local_audio/`；`window_icon_*.png`
  /// → 固定目录；同事务改对应 `StoredPath` 值（D2-app）。
  d2LayoutApp('d2/layout_app', HostStepSide.app),

  /// `<data_dir>/support/dictionaries` → 与 app 同布局（D2-server，§10 Q9）。
  d2LayoutServer('d2/layout_server', HostStepSide.server),

  /// `<数据根>/lnreader/state.json` 与 `storage/*.json` → 三张 `lnreader_*` 表（M2b）。
  m2LnreaderImport('m2/lnreader_import', HostStepSide.app),

  /// 旧版留下的 JSON 下载计划最后导入一次（N1）。
  n1LegacyPlansFinal('n1/legacy_plans_final', HostStepSide.app);

  const V183HostStepId(this.id, this.side);

  /// 账本 id。
  final String id;

  /// 跑在哪个宿主上。
  final HostStepSide side;

  /// [side] 上的全部步骤（按执行顺序）。
  static List<V183HostStepId> on(HostStepSide side) => <V183HostStepId>[
    for (final V183HostStepId step in values)
      if (step.side == side) step,
  ];
}

/// 一个宿主文件步骤的实现位。
sealed class HostStep {
  const HostStep(this.id);

  /// 哪个步骤。
  final V183HostStepId id;
}

/// 还没实现的步骤：执行器跳过、不记账本，实现 PR 换成 [FileHostStep]。收口时必须
/// 一个不剩（[HostStepRunner.pendingSteps]）。
final class PendingHostStep extends HostStep {
  /// 见字段。
  const PendingHostStep(super.id, {required this.owner});

  /// 负责实现的 PR（设计 §8 的 PR 名）。
  final String owner;
}

/// 已实现的步骤（崩溃纪律见库文档）。
abstract base class FileHostStep extends HostStep {
  /// 见字段。
  const FileHostStep(super.id);

  /// 第 1 步：复制成目标旁的暂存件。必须幂等（覆盖写），可重复跑；不得改库。
  Future<void> prepare();

  /// 第 2 步：在执行器开的库事务里改值（账本行已在同一事务里认领）。返回的诊断计数
  /// （搬了什么、从哪到哪）写进账本 `detail_json`，回滚说明按它反向搬。
  Future<Map<String, Object?>> apply(FushiDatabase db);

  /// 第 3 步：提交暂存件、删源 / 改名留档。必须幂等：已完成的步骤每次启动都会再调。
  Future<void> finish();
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

  /// 本次失败的步骤（其余步骤照常跑完）。宿主负责上报。
  final List<HostStepFailure> failed;
}

/// 宿主文件步骤执行器（见库文档）。
final class HostStepRunner {
  /// [steps] 必须恰好覆盖 [side] 上的全部步骤、按 [V183HostStepId] 的顺序给出——
  /// 漏一个、多一个、顺序不对都在构造期抛 [ArgumentError]。
  HostStepRunner({
    required this.db,
    required this.side,
    required List<HostStep> steps,
    this.faults,
  }) : steps = List<HostStep>.unmodifiable(steps) {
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

  /// 还没实现的步骤（`<id> (<负责 PR>)`）；收口时必须为空。
  List<String> get pendingSteps => <String>[
    for (final HostStep step in steps)
      if (step is PendingHostStep) '${step.id.id} (${step.owner})',
  ];

  /// 按序执行全部步骤（见库文档的崩溃纪律与失败隔离）。不抛：失败的步骤在
  /// [HostStepReport.failed] 里。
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
          } on Object catch (error, stack) {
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
          StateError('host step ${id.id} is not implemented (${step.owner})'),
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
      await step.finish();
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
    await step.finish();
    return claimed ? HostStepOutcome.applied : HostStepOutcome.alreadyDone;
  }
}
