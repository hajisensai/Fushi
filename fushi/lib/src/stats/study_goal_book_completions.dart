import 'package:drift/drift.dart';
import 'package:fushi/src/media/privacy/visible_stat_facts.dart';
import 'package:fushi/src/stats/study_goal_record.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/profile/combo/combo_profiles.dart';
import 'package:fushi_engine/stats/stat_facts.dart';

/// 当前读完标记，按可切换的 Profile 与本机 bookKey 分组。配对有声书与
/// 正文书共用一个标记。保留原始时刻，由各 Profile 的统计历法分桶。
///
/// 标记本身没有 Profile。多配置时先认显式绑定，再看这本书在全部历史里
/// 是否只有一个配置有学习记录；无从归属的标记不计入任何配置。
Future<Map<int, Map<String, DateTime>>> loadStudyGoalBookCompletions(
  FushiDatabase db,
) async {
  final $EpubBooksTable books = db.epubBooks;
  final List<TypedResult> rows =
      await (db.selectOnly(books)
            ..addColumns(<Expression<Object>>[books.bookKey, books.completedAt])
            ..where(
              books.completedAt.isNotNull() &
                  books.format.isIn(
                    BookFormat.values.map((BookFormat f) => f.dbValue),
                  ),
            ))
          .get();
  if (rows.isEmpty) return const <int, Map<String, DateTime>>{};
  final Map<String, DateTime> marks = <String, DateTime>{
    for (final TypedResult row in rows)
      row.read(books.bookKey)!: row.read(books.completedAt)!.toLocal(),
  }..remove('');
  final Set<int> profiles = <int>{
    for (final ProfileRow profile in await listedComboProfiles(db)) profile.id,
  };
  if (profiles.length <= 1) {
    return Map<int, Map<String, DateTime>>.unmodifiable(
      <int, Map<String, DateTime>>{
        profiles.singleOrNull ?? 0: Map<String, DateTime>.unmodifiable(marks),
      },
    );
  }

  final Map<String, int> bound = <String, int>{
    for (final BookProfileRow binding in await db.getAllBookProfiles())
      if (profiles.contains(binding.profileId) &&
          marks.containsKey(binding.bookKey))
        binding.bookKey: binding.profileId,
  };
  final Map<String, Set<int>> readers = <String, Set<int>>{};
  if (bound.length < marks.length) {
    for (final int profileId in profiles) {
      final StatFacts facts = await loadRawStatFacts(
        db,
        use: StatRawUse.studyGoals,
        profileId: profileId,
        scope: const StatFactsScope.domain(kActivityMediaBook),
      );
      for (final StatFact fact in facts.dailyBooks) {
        final String key = fact.mediaKey;
        if (!marks.containsKey(key) || bound.containsKey(key)) continue;
        if (fact.ms > 0 || fact.chars > 0 || fact.pages > 0) {
          (readers[key] ??= <int>{}).add(profileId);
        }
      }
    }
  }
  final Map<int, Map<String, DateTime>> grouped =
      <int, Map<String, DateTime>>{};
  marks.forEach((String key, DateTime at) {
    final int? owner = bound[key] ?? readers[key]?.singleOrNull;
    if (owner != null) (grouped[owner] ??= <String, DateTime>{})[key] = at;
  });
  return Map<int, Map<String, DateTime>>.unmodifiable({
    for (final MapEntry<int, Map<String, DateTime>> entry in grouped.entries)
      entry.key: Map<String, DateTime>.unmodifiable(entry.value),
  });
}

bool hasStudyGoalBooks(Iterable<StudyGoal> goals) =>
    goals.any((StudyGoal goal) => goal.metric == StudyGoalId.booksCompleted);

/// 每次刷新共用一次查询，含钉在其他配置的小组件。无本数目标时不查。
class StudyGoalBookSource {
  StudyGoalBookSource(this._db);
  final FushiDatabase _db;
  late final Future<Map<int, Map<String, DateTime>>> _byProfile =
      loadStudyGoalBookCompletions(_db);

  Future<Map<String, DateTime>> forGoals(
    Iterable<StudyGoal> goals, {
    int? profileId,
  }) async {
    if (!hasStudyGoalBooks(goals)) return const <String, DateTime>{};
    final int id = profileId ?? await _db.resolveActiveProfileId();
    return (await _byProfile)[id] ?? const <String, DateTime>{};
  }
}
