import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/settings/study_goals_cli.dart';
import 'package:fushi/src/stats/study_goal_record.dart';
import 'package:fushi_core/fushi_core.dart';

void main() {
  test(
    'legacy character targets still default to daily for unsupported yearly',
    () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final PreferencesRepository prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      await prefs.setReadingGoalDailyChars(500);
      await prefs.setReadingGoalWeeklyChars(3500);
      await prefs.setReadingGoalPeriod(StudyGoalPeriod.yearly);
      expect(prefs.readingGoalPeriod, StudyGoalPeriod.daily);
      expect(prefs.readingGoalActiveChars, 500);
      final StudyGoal goal = prefs.studyGoals.firstWhere(
        (StudyGoal g) => g.metric == StudyGoalId.chars,
      );
      expect(goal.period, StudyGoalPeriod.daily);
      expect(goal.target, 500);
    },
  );

  test('CLI enforces the supported periods on add and update', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    await prefs.setStudyGoals(const <StudyGoal>[]);
    const Map<String, String> books = <String, String>{
      'metric': 'booksCompleted',
      'target': '30',
      'language': 'ja',
    };
    for (final Map<String, String> fields in <Map<String, String>>[
      <String, String>{...books, 'period': 'daily'},
      <String, String>{...books, 'period': 'weekly'},
      <String, String>{...books, 'days': '1,3'},
      <String, String>{...books, 'metric': 'reading', 'period': 'yearly'},
    ]) {
      await expectLater(addStudyGoalForCli(prefs, fields), throwsArgumentError);
    }
    expect(prefs.studyGoals, isEmpty);
    final Map<String, Object?> added = await addStudyGoalForCli(prefs, books);
    expect(added['period'], 'yearly');
    expect(added['unit'], 'count');
    expect(added['language'], 'ja');
    final String id = added['id']! as String;
    await expectLater(
      updateStudyGoalForCli(prefs, id, <String, String>{
        'metric': 'chars',
        'period': 'yearly',
      }),
      throwsArgumentError,
    );
    expect(prefs.studyGoals.single.metric, StudyGoalId.booksCompleted);
    await updateStudyGoalForCli(prefs, id, <String, String>{
      'period': 'monthly',
      'target': '2',
    });
    expect(prefs.studyGoals.single.period, StudyGoalPeriod.monthly);
    expect(prefs.studyGoals.single.target, 2);
  });
}
