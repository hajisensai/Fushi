import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/widget_snapshot.dart';
import 'package:fushi/src/stats/stat_window.dart';
import 'package:fushi/src/stats/study_goals.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/stats/stat_facts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PreferencesRepository prefs;
  const WidgetImmersionInput empty = WidgetImmersionInput();

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    await prefs.setStatDayResetHour(4);
    await prefs.setDefaultContentLanguage('ja');
  });

  StudyGoal books(String id, String? language, {bool monthly = false}) =>
      StudyGoal(
        id: id,
        metric: StudyGoalId.booksCompleted,
        period: monthly ? StudyGoalPeriod.monthly : StudyGoalPeriod.yearly,
        target: monthly ? 2 : 30,
        language: language,
      );

  WidgetGoalsInput input(
    List<StudyGoal> goals,
    Map<String, DateTime> marks, {
    Map<String, String> languages = const {},
  }) => buildStudyGoalsInput(
    prefs: prefs,
    goals: goals,
    mediaLanguages: languages,
    daily: const <StatFact>[],
    window: StatWindow(DateTime(2024, 10, 1, 4), prefs.statCalendar),
    minedByDay: const <String, int>{},
    completedBooks: marks,
  );

  List<StudyGoalProgress> onDay(WidgetGoalsInput data, String day) =>
      computeStudyGoals(
        goals: data,
        immersion: empty,
        day: day,
        reviewsByDay: null,
      );

  test(
    'books completed includes January outside the heatmap, respects script and default language and has no daily quota',
    () {
      final WidgetGoalsInput data = input(
        [
          books('ja', 'ja'),
          books('zh', 'zh'),
          books('traditional', 'zh-Hant'),
          books('all', null),
        ],
        {
          for (int i = 1; i <= 7; i++) 'novel-$i': DateTime(2024, 1, i, 4),
          'tw': DateTime(2024, 3, 1, 9),
          'cn': DateTime(2024, 3, 2, 9),
          'prior': DateTime(2024, 1, 1, 3, 59),
          'future': DateTime(2024, 10, 2, 4),
        },
        languages: {'novel-1': 'ja-JP', 'tw': 'zh-TW', 'cn': 'zh-Hans'},
      );
      final List<StudyGoalProgress> result = onDay(data, '2024-10-01');
      expect(result.map((StudyGoalProgress g) => g.value), [7, 2, 1, 9]);
      final StudyGoalProgress g = result.first;
      expect(studyGoalBookProgressLabel(g), '7 / 30 books (23%)');
      expect(g.periodDaysLeft, 92);
      expect(studyGoalStatusLabel(g), '23 books left · ≈ 1 book every 4 days');
      expect(g.splitsPeriod, isFalse);
      expect(g.todayShare, 0);
      expect(g.days, isEmpty);
      expect(studyGoalDailyShare(g.goal, '2024-10-01'), isNull);
      expect(
        studyGoalDailySeries(
          goal: g.goal,
          goals: data,
          immersion: empty,
          dayKeys: ['2024-01-07', '2024-01-08'],
          reviewsByDay: null,
        ),
        [1, 0],
      );
    },
  );

  test(
    'books completed buckets leap day, month and year at the local statistical boundary',
    () {
      final WidgetGoalsInput data = input(
        [books('m', null, monthly: true), books('y', null)],
        {
          'old': DateTime(2024, 1, 1, 3, 59).toUtc(),
          'new': DateTime(2024, 1, 1, 4),
          'leap': DateTime(2024, 2, 29, 4),
          'late': DateTime(2024, 3, 1, 3, 59),
          'march': DateTime(2024, 3, 1, 4),
          'lateDec': DateTime(2025, 1, 1, 3, 59),
          'next': DateTime(2025, 1, 1, 4),
        },
      );
      expect(onDay(data, '2024-01-01').last.periodDaysLeft, 366);
      expect(onDay(data, '2024-01-01').last.value, 1);
      final StudyGoalProgress leap = onDay(data, '2024-02-29').first;
      expect(leap.value, 2);
      expect(leap.state, StudyGoalState.completed);
      expect(leap.periodDaysLeft, 1);
      expect(onDay(data, '2024-03-01').first.value, 1);
      expect(onDay(data, '2024-12-31').last.value, 5);
      expect(onDay(data, '2025-01-01').last.value, 1);
    },
  );
}
