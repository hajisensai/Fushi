/// 学习目标的「算什么」（`StudyGoal.metric`）。纯 Dart（偏好层也要读）。
library;

import 'package:fushi/src/stats/study_goal_period.dart';

/// 目标的度量（wire 值与小组件快照 `goals[].id`、记录 JSON 的 `metric` 同值，冻结）。
enum StudyGoalId {
  total('total'),
  reading('reading'),
  listening('listening'),
  watching('watching'),
  reviews('reviews'),
  mined('mined'),
  chars('chars'),
  booksCompleted('booksCompleted');

  const StudyGoalId(this.wire);
  final String wire;

  /// 时长类目标：进度的 value / target 是毫秒。
  bool get isTime =>
      this == total || this == reading || this == listening || this == watching;

  /// 仅读完本数有完整的全年数据，其他目标的日面可能只覆盖最近几周。
  List<StudyGoalPeriod> get supportedPeriods => this == booksCompleted
      ? const <StudyGoalPeriod>[StudyGoalPeriod.monthly, StudyGoalPeriod.yearly]
      : const <StudyGoalPeriod>[
          StudyGoalPeriod.daily,
          StudyGoalPeriod.weekly,
          StudyGoalPeriod.monthly,
        ];

  StudyGoalPeriod get defaultPeriod =>
      this == booksCompleted ? StudyGoalPeriod.yearly : StudyGoalPeriod.daily;

  StudyGoalPeriod periodOrDefault(StudyGoalPeriod period) =>
      supportedPeriods.contains(period) ? period : defaultPeriod;

  /// 读完本数看全期进度，不按星期分配。
  bool get supportsActiveWeekdays => this != booksCompleted;

  /// 能按语言过滤（字数、时长与读完本数按媒体内容语言；复习 / 制卡没有语言）。
  bool get languageScoped => this != reviews && this != mined;

  static StudyGoalId? fromWire(String wire) {
    for (final StudyGoalId g in values) {
      if (g.wire == wire) return g;
    }
    return null;
  }
}
