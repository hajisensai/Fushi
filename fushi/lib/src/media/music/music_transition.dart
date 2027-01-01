/// 两首歌之间怎么衔接的值对象：设置里的三选一（[MusicTransitionMode]）、引擎交给后端的这一处衔接
/// （[MusicTransition]）、native 选出来的衔接方案（[MusicMixPlan]）。
///
/// 选点规则全在 native `ffc_mana_plan_transition`（native/fushi_compute/src/music_analysis/mix_plan.rs），
/// 这里不写；执行在 `music_crossfade.dart`。设计见 docs/specs/2027-01-01-music-smart-transition-design.md。
library;

import 'package:flutter/foundation.dart' show immutable;

/// 设置「歌曲衔接」（偏好 `music_transition_mode`，wire 值冻结）。
enum MusicTransitionMode {
  /// 不淡入淡出（真无缝照旧）。
  off('off'),

  /// 固定长度交叉淡入。
  crossfade('crossfade'),

  /// 智能衔接：按节奏和段落选位置，没把握时退回交叉淡入。
  smart('automix');

  const MusicTransitionMode(this.wire);

  final String wire;

  /// 没存过（或认不出）时按旧的「交叉淡入」时长推：大于 0 = 交叉淡入，否则关。老用户的设置不变。
  static MusicTransitionMode fromPrefs(String? wire, {required int legacyMs}) {
    for (final MusicTransitionMode m in values) {
      if (m.wire == wire) return m;
    }
    return legacyMs > 0 ? crossfade : off;
  }
}

/// 没设过时长时用的交叉淡入长度（毫秒）：第一次选「交叉淡入」，以及智能衔接退回普通淡入。
const int kMusicDefaultCrossfadeMs = 4000;

/// 智能衔接选中的是哪一级（= native `TIER_*`）。
enum MusicMixTier {
  /// 首拍对首拍叠几小节。
  beatmatched,

  /// 落在小节首拍上。
  bar,

  /// 前一首自己在淡出。
  ownFade,

  /// 裁掉首尾静音。
  trim,
}

/// 一个衔接方案（媒体时间，相对各自曲目开头）。
@immutable
class MusicMixPlan {
  const MusicMixPlan({
    required this.tier,
    required this.exit,
    required this.entry,
    required this.overlap,
    required this.fadeIn,
    required this.keepTail,
  });

  final MusicMixTier tier;

  /// 前一首放到这里时后一首开始出声，也是前一首淡出的起点。
  final Duration exit;

  /// 后一首从这里开始放。
  final Duration entry;

  /// 两首一起响多久，之后前一首不再出声。
  final Duration overlap;

  /// 后一首的淡入长度（≤ [overlap]）。
  final Duration fadeIn;

  /// 前一首自己已经在淡出，不再给它加淡出。
  final bool keepTail;

  @override
  bool operator ==(Object other) =>
      other is MusicMixPlan &&
      other.tier == tier &&
      other.exit == exit &&
      other.entry == entry &&
      other.overlap == overlap &&
      other.fadeIn == fadeIn &&
      other.keepTail == keepTail;

  @override
  int get hashCode => Object.hash(tier, exit, entry, overlap, fadeIn, keepTail);

  @override
  String toString() =>
      'MusicMixPlan(${tier.name}, exit: $exit, entry: $entry, '
      'overlap: $overlap, fadeIn: $fadeIn, keepTail: $keepTail)';
}

/// 当前 → 下一首这一处怎么接。只有支持交叉淡入的后端理会后两种，其余照常无缝。
@immutable
class MusicTransition {
  const MusicTransition._({required this.crossfades}) : plan = null;

  /// 照 [plan] 接；来不及（离开点已经过了）时退回固定长度交叉淡入。
  const MusicTransition.planned(MusicMixPlan this.plan) : crossfades = true;

  /// 无缝（不淡）。
  static const MusicTransition gapless = MusicTransition._(crossfades: false);

  /// 固定长度交叉淡入（长度取输出设置）。
  static const MusicTransition crossfade = MusicTransition._(crossfades: true);

  /// 两首要叠着响（需要第二个实例）。
  final bool crossfades;

  final MusicMixPlan? plan;

  @override
  bool operator ==(Object other) =>
      other is MusicTransition &&
      other.crossfades == crossfades &&
      other.plan == plan;

  @override
  int get hashCode => Object.hash(crossfades, plan);

  @override
  String toString() => plan != null
      ? 'planned($plan)'
      : crossfades
      ? 'crossfade'
      : 'gapless';
}

/// 智能衔接对当前这一处的结论（信号路径面板显示；[planned] 之外都是普通交叉淡入）。
enum MusicSmartTransitionState {
  /// 还在分析。
  analyzing,

  /// 有方案。
  planned,

  /// 不是本机文件（在线 / 服务器 / 光盘）。
  notLocal,

  /// 没有有把握的衔接点（拍子不清晰、人声一直到结尾……）。
  noPoint,

  /// 曲目太短或太长。
  length,

  /// 分析失败 / 结果不可信。
  failed,

  /// 省电模式下不做新分析。
  powerSave,
}

/// [fromUid] → [toUid] 这一处的结论。
@immutable
class MusicSmartTransition {
  const MusicSmartTransition({
    required this.fromUid,
    required this.toUid,
    required this.state,
    this.plan,
  });

  final String fromUid;
  final String toUid;
  final MusicSmartTransitionState state;

  /// [MusicSmartTransitionState.planned] 时非空。
  final MusicMixPlan? plan;

  @override
  bool operator ==(Object other) =>
      other is MusicSmartTransition &&
      other.fromUid == fromUid &&
      other.toUid == toUid &&
      other.state == state &&
      other.plan == plan;

  @override
  int get hashCode => Object.hash(fromUid, toUid, state, plan);

  @override
  String toString() => 'MusicSmartTransition($fromUid → $toUid, $state, $plan)';
}
