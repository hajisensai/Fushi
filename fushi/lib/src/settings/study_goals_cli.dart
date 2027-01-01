/// 「目标」子页的目标列表（`study_goals.list`）在控制通道上的等价操作：
/// `fushi_cli config items study_goals.list ls|add|set|rm`。
///
/// 记录 = 一条 [StudyGoal]（id 即目标 id），顺序即偏好里的记录顺序。增删改与重排都走
/// 编辑面板 / 列表同一组偏好方法（`addStudyGoal` / `updateStudyGoal` /
/// `removeStudyGoal` / `reorderStudyGoals`），新目标 id 同面板用 [newStudyGoalId]。
library;

import 'package:fushi_engine/stats/study_goal_language.dart'
    show resolveStudyGoalLanguage;

import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/stats/study_goal_record.dart';

Map<String, Object?> _record(StudyGoal goal, int index) => <String, Object?>{
  'id': goal.id,
  'position': index,
  'metric': goal.metric.wire,
  'period': goal.period.wire,
  'target': goal.target,
  'unit': goal.metric.isTime ? 'minutes' : 'count',
  'language': goal.language ?? 'all',
  'days': goal.activeWeekdays.isEmpty
      ? 'all'
      : (goal.activeWeekdays.toList()..sort()).join(','),
};

/// 当前目标列表（记录形式）。
List<Map<String, Object?>> listStudyGoalsForCli(PreferencesRepository prefs) {
  final List<StudyGoal> goals = prefs.studyGoals;
  return <Map<String, Object?>>[
    for (int i = 0; i < goals.length; i++) _record(goals[i], i),
  ];
}

StudyGoalId _parseMetric(String raw) =>
    StudyGoalId.fromWire(raw.trim()) ??
    (throw ArgumentError(
      'metric 取 ${StudyGoalId.values.map((StudyGoalId m) => m.wire).join(' / ')}',
    ));

StudyGoalPeriod _parsePeriod(String raw, StudyGoalId metric) {
  for (final StudyGoalPeriod p in metric.supportedPeriods) {
    if (p.wire == raw.trim()) return p;
  }
  throw ArgumentError(
    '${metric.wire} 目标的 period 取 ${metric.supportedPeriods.map((StudyGoalPeriod p) => p.wire).join(' / ')}',
  );
}

int _parseTarget(String raw) {
  final int? value = int.tryParse(raw.trim());
  if (value == null || value < 1) {
    throw ArgumentError('target 必须是 ≥1 的整数（时长类单位是分钟，其余是条数 / 字数）');
  }
  return value;
}

/// `all` / 空 = 全部语言（null）；否则必须是认得出的 BCP-47 语言标签。
String? _parseLanguage(String raw, StudyGoalId metric) {
  final String tag = raw.trim();
  if (tag.isEmpty || tag == 'all') return null;
  if (!metric.languageScoped) {
    throw ArgumentError('${metric.wire} 目标不分语言，language 只能是 all');
  }
  if (resolveStudyGoalLanguage(tag) == null) {
    throw ArgumentError('认不出语言「$tag」（写 BCP-47 标签，如 ja / zh-Hans / en）');
  }
  return tag;
}

/// `all` / 空 = 每天；否则逗号分隔的 ISO 星期（1 = 周一 … 7 = 周日）。
Set<int> _parseDays(String raw, StudyGoalId metric) {
  final String text = raw.trim();
  if (text.isEmpty || text == 'all') return const <int>{};
  if (!metric.supportsActiveWeekdays) {
    throw ArgumentError('${metric.wire} 目标不分生效日，days 只能是 all');
  }
  final Set<int> days = <int>{};
  for (final String part in text.split(',')) {
    final int? d = int.tryParse(part.trim());
    if (d == null || d < DateTime.monday || d > DateTime.sunday) {
      throw ArgumentError('days 写逗号分隔的 1–7（1 = 周一），或 all = 每天');
    }
    days.add(d);
  }
  return days;
}

int _indexOf(List<StudyGoal> goals, String id) {
  final int index = goals.indexWhere((StudyGoal g) => g.id == id);
  if (index < 0) {
    throw ArgumentError('没有目标「$id」（config items study_goals.list ls）');
  }
  return index;
}

/// 把 [id] 移到第 [to] 位（同列表拖动：只改顺序，记录不增不减）。
Future<void> _move(PreferencesRepository prefs, String id, String raw) async {
  final int? to = int.tryParse(raw.trim());
  if (to == null || to < 0) {
    throw ArgumentError('position 必须是 ≥0 的整数（0 = 最前）');
  }
  final List<String> ids = <String>[
    for (final StudyGoal g in prefs.studyGoals) g.id,
  ];
  ids.remove(id);
  ids.insert(to.clamp(0, ids.length), id);
  await prefs.reorderStudyGoals(ids);
}

/// 新增一条目标（追加在末尾，同面板「添加目标」）；给了 `position` 再挪过去。
Future<Map<String, Object?>> addStudyGoalForCli(
  PreferencesRepository prefs,
  Map<String, String> fields,
) async {
  final String? metricRaw = fields['metric'];
  final String? targetRaw = fields['target'];
  if (metricRaw == null || targetRaw == null) {
    throw ArgumentError('新增目标需要 metric 与 target');
  }
  final StudyGoalId metric = _parseMetric(metricRaw);
  final StudyGoal goal = StudyGoal(
    id: newStudyGoalId(),
    metric: metric,
    period: fields['period'] == null
        ? metric.defaultPeriod
        : _parsePeriod(fields['period']!, metric),
    target: _parseTarget(targetRaw),
    language: _parseLanguage(fields['language'] ?? '', metric),
    activeWeekdays: _parseDays(fields['days'] ?? '', metric),
  );
  await prefs.addStudyGoal(goal);
  final String? position = fields['position'];
  if (position != null) await _move(prefs, goal.id, position);
  final List<StudyGoal> goals = prefs.studyGoals;
  final int index = _indexOf(goals, goal.id);
  return _record(goals[index], index);
}

/// 改一条（只改给出的字段）。
Future<Map<String, Object?>> updateStudyGoalForCli(
  PreferencesRepository prefs,
  String id,
  Map<String, String> fields,
) async {
  final List<StudyGoal> goals = prefs.studyGoals;
  final StudyGoal current = goals[_indexOf(goals, id)];
  final StudyGoalId metric = fields['metric'] == null
      ? current.metric
      : _parseMetric(fields['metric']!);
  final String? languageRaw = fields['language'];
  final StudyGoal next = current.copyWith(
    metric: metric,
    period: fields['period'] == null
        ? null
        : _parsePeriod(fields['period']!, metric),
    target: fields['target'] == null ? null : _parseTarget(fields['target']!),
    language: languageRaw == null
        ? null
        : () => _parseLanguage(languageRaw, metric),
    activeWeekdays: fields['days'] == null
        ? null
        : _parseDays(fields['days']!, metric),
  );
  if (next != current) await prefs.updateStudyGoal(next);
  final String? position = fields['position'];
  if (position != null) await _move(prefs, id, position);
  final List<StudyGoal> after = prefs.studyGoals;
  final int index = _indexOf(after, id);
  return _record(after[index], index);
}

Future<void> removeStudyGoalForCli(
  PreferencesRepository prefs,
  String id,
) async {
  _indexOf(prefs.studyGoals, id);
  await prefs.removeStudyGoal(id);
}
