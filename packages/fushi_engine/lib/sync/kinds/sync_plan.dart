/// 同步计划（架构重构 B6）：一轮同步「跑哪些阶段、按什么顺序」由 [SyncPlan.build] 从种类
/// 登记表（`sync_kind.dart`）算出来，不再写死在编排函数的语句顺序与注释里。
///
/// 顺序 = 拓扑排序：
/// - 种类之间的先后依赖（[SyncKind.dependsOn] 与通道专属的 [SyncBound.after]）；
/// - 阶段产物的数据流（[SyncStageFlow.requires] / [SyncStageFlow.uses] ←
///   [SyncStageFlow.produces]）；
/// - 没有依赖关系的阶段按 [SyncStageId] 的声明顺序。
///
/// 轻量路径（只同步合集、只传一类资产）是同一张表上的另一份选集，不是另写一段顺序。
library;

import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:meta/meta.dart';

/// 计划构建失败：依赖成环，或某个阶段必需的产物没有阶段产出。登记表写错了才会出现，
/// 属于程序错误。
final class SyncPlanError extends Error {
  SyncPlanError(this.message);

  final String message;

  @override
  String toString() => 'SyncPlanError: $message';
}

/// 一个种类没进计划的原因。
sealed class SyncKindSkip {
  const SyncKindSkip();
}

/// 这条通道不同步这个种类（[SyncUnsupported]）。
final class SyncKindUnsupportedOnChannel extends SyncKindSkip {
  const SyncKindUnsupportedOnChannel(this.reason);

  final String reason;
}

/// 放行它的开关都关着。
final class SyncKindDisabled extends SyncKindSkip {
  const SyncKindDisabled();
}

/// 计划里的一个阶段，以及它这一轮替哪些种类干活（基础设施阶段为空）。
final class SyncPlannedStage {
  const SyncPlannedStage(this.stage, this.kinds);

  final SyncStageId stage;
  final Set<SyncKindId> kinds;

  @override
  String toString() => stage.name;
}

/// 一条通道上、一份种类选集的阶段序列。
final class SyncPlan {
  const SyncPlan._({
    required this.channel,
    required this.stages,
    required this.skipped,
  });

  /// 为 [channel] 排出 [kinds] 的阶段序列。
  ///
  /// [enabled]：用户开关。null = 显式动作（设置页的上传 / 下载、合集防抖轻量同步）：
  /// 选了就跑，不看开关。
  ///
  /// [table] / [flowOf] 只给测试换表、换数据流（验证成环 / 缺产出者 / 多产出者的报错）；
  /// 生产恒用 [kSyncKinds] 与各阶段自己声明的 [SyncStageId.flow]。
  factory SyncPlan.build({
    required SyncChannelSemantics channel,
    required Set<SyncKindId> kinds,
    Set<SyncToggle>? enabled,
    @visibleForTesting List<SyncKind> table = kSyncKinds,
    @visibleForTesting SyncStageFlow Function(SyncStageId stage)? flowOf,
  }) {
    SyncStageFlow flow(SyncStageId stage) => flowOf?.call(stage) ?? stage.flow;
    final Map<SyncStageId, Set<SyncKindId>> served =
        <SyncStageId, Set<SyncKindId>>{};
    final Map<SyncKindId, SyncStageId> stageOfKind =
        <SyncKindId, SyncStageId>{};
    final Map<SyncKindId, SyncBound> boundOfKind = <SyncKindId, SyncBound>{};
    final Map<SyncKindId, SyncKindSkip> skipped = <SyncKindId, SyncKindSkip>{};

    final Map<SyncKindId, SyncKind> kindOf = <SyncKindId, SyncKind>{};
    for (final SyncKind kind in table) {
      if (!kinds.contains(kind.id)) continue;
      kindOf[kind.id] = kind;
      switch (kind.bindingOn(channel)) {
        case SyncUnsupported(:final String reason):
          skipped[kind.id] = SyncKindUnsupportedOnChannel(reason);
        case final SyncBound bound:
          if (enabled != null &&
              bound.enabledBy.isNotEmpty &&
              !bound.enabledBy.any(enabled.contains)) {
            skipped[kind.id] = const SyncKindDisabled();
            continue;
          }
          (served[bound.stage] ??= <SyncKindId>{}).add(kind.id);
          stageOfKind[kind.id] = bound.stage;
          boundOfKind[kind.id] = bound;
      }
    }

    // 基础设施阶段按需进计划：计划里有阶段要某个产物、而没有阶段产出它时，把产出它的
    // 基础设施阶段拉进来（它自己的 requires 再递归）。
    SyncStageId? producerInPlan(SyncProduct product) {
      for (final SyncStageId stage in served.keys) {
        if (flow(stage).produces.contains(product)) return stage;
      }
      return null;
    }

    bool grew = true;
    while (grew) {
      grew = false;
      for (final SyncStageId stage in served.keys.toList()) {
        for (final SyncProduct product in <SyncProduct>{
          ...flow(stage).requires,
          ...flow(stage).uses,
        }) {
          if (producerInPlan(product) != null) continue;
          SyncStageId? infra;
          for (final SyncStageId candidate in SyncStageId.values) {
            if (flow(candidate).infrastructure &&
                flow(candidate).produces.contains(product)) {
              infra = candidate;
              break;
            }
          }
          if (infra != null) {
            served[infra] = <SyncKindId>{};
            grew = true;
          } else if (flow(stage).requires.contains(product)) {
            throw SyncPlanError(
              'stage ${stage.name} requires ${product.name}, but no stage in '
              'the ${channel.name} plan produces it',
            );
          }
        }
      }
    }

    // 一个产物在一份计划里至多一个产出者，否则消费方读到谁的不确定。
    for (final SyncProduct product in SyncProduct.values) {
      final List<SyncStageId> producers = <SyncStageId>[
        for (final SyncStageId stage in served.keys)
          if (flow(stage).produces.contains(product)) stage,
      ];
      if (producers.length > 1) {
        throw SyncPlanError(
          '${product.name} is produced by more than one stage in the '
          '${channel.name} plan: ${producers.map((s) => s.name).join(', ')}',
        );
      }
    }

    // 边：先 → 后。
    final Map<SyncStageId, Set<SyncStageId>> before =
        <SyncStageId, Set<SyncStageId>>{
          for (final SyncStageId stage in served.keys) stage: <SyncStageId>{},
        };
    for (final SyncStageId stage in served.keys) {
      for (final SyncProduct product in <SyncProduct>{
        ...flow(stage).requires,
        ...flow(stage).uses,
      }) {
        final SyncStageId? producer = producerInPlan(product);
        if (producer != null && producer != stage) before[stage]!.add(producer);
      }
    }
    for (final MapEntry<SyncKindId, SyncStageId> entry in stageOfKind.entries) {
      final SyncKind kind = kindOf[entry.key]!;
      for (final SyncKindId dependency in <SyncKindId>{
        ...kind.dependsOn,
        ...boundOfKind[entry.key]!.after,
      }) {
        final SyncStageId? first = stageOfKind[dependency];
        if (first != null && first != entry.value) {
          before[entry.value]!.add(first);
        }
      }
    }

    // Kahn：每次取「前置都已排好」的阶段里声明最靠前的那个，结果唯一且稳定。
    final List<SyncPlannedStage> ordered = <SyncPlannedStage>[];
    final Set<SyncStageId> placed = <SyncStageId>{};
    final List<SyncStageId> pending = served.keys.toList()
      ..sort((SyncStageId a, SyncStageId b) => a.index.compareTo(b.index));
    while (pending.isNotEmpty) {
      SyncStageId? next;
      for (final SyncStageId stage in pending) {
        if (before[stage]!.every(placed.contains)) {
          next = stage;
          break;
        }
      }
      if (next == null) {
        throw SyncPlanError(
          'dependency cycle among stages of the ${channel.name} plan: '
          '${pending.map((s) => s.name).join(', ')}',
        );
      }
      pending.remove(next);
      placed.add(next);
      ordered.add(
        SyncPlannedStage(next, Set<SyncKindId>.unmodifiable(served[next]!)),
      );
    }

    return SyncPlan._(
      channel: channel,
      stages: List<SyncPlannedStage>.unmodifiable(ordered),
      skipped: Map<SyncKindId, SyncKindSkip>.unmodifiable(skipped),
    );
  }

  /// 全量 sweep：随 sweep 跑的种类 + 用户开关。
  factory SyncPlan.sweep({
    required SyncChannelSemantics channel,
    required Set<SyncToggle> enabled,
  }) => SyncPlan.build(
    channel: channel,
    kinds: kSweepSyncKinds,
    enabled: enabled,
  );

  final SyncChannelSemantics channel;

  /// 按执行顺序。
  final List<SyncPlannedStage> stages;

  /// 选了但没进计划的种类及原因。
  final Map<SyncKindId, SyncKindSkip> skipped;

  /// 阶段 id 序列（测试与诊断用）。
  List<SyncStageId> get stageIds => <SyncStageId>[
    for (final SyncPlannedStage stage in stages) stage.stage,
  ];
}
