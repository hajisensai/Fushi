import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/sync_manager.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi_engine/sync/ttu_models.dart';

TtuStatistics _stat({
  String dateKey = '2026-01-15',
  int charactersRead = 1000,
  double readingTimeSec = 3600,
  int minReadingSpeed = 300,
  int altMinReadingSpeed = 280,
  int lastReadingSpeed = 350,
  int maxReadingSpeed = 400,
  int lastStatisticModified = 1000,
}) => TtuStatistics(
  title: 'Book',
  dateKey: dateKey,
  charactersRead: charactersRead,
  readingTimeSec: readingTimeSec,
  minReadingSpeed: minReadingSpeed,
  altMinReadingSpeed: altMinReadingSpeed,
  lastReadingSpeed: lastReadingSpeed,
  maxReadingSpeed: maxReadingSpeed,
  lastStatisticModified: lastStatisticModified,
);

void main() {
  group('high-water merge', () {
    test('disjoint dates are unioned', () {
      final local = [_stat(dateKey: '2026-01-01')];
      final remote = [_stat(dateKey: '2026-01-02')];
      final merged = mergeStatistics(local, remote, StatisticsSyncMode.merge);
      expect(merged.length, 2);
    });

    test('same date takes max of charactersRead and readingTime', () {
      final local = [_stat(charactersRead: 1000, readingTimeSec: 3600)];
      final remote = [_stat(charactersRead: 1500, readingTimeSec: 2000)];
      final merged = mergeStatistics(local, remote, StatisticsSyncMode.merge);
      expect(merged.length, 1);
      expect(merged.first.charactersRead, 1500);
      expect(merged.first.readingTimeSec, 3600);
    });

    test('same date takes min of minReadingSpeed (both nonzero)', () {
      final local = [_stat(minReadingSpeed: 300)];
      final remote = [_stat(minReadingSpeed: 200)];
      final merged = mergeStatistics(local, remote, StatisticsSyncMode.merge);
      expect(merged.first.minReadingSpeed, 200);
    });

    test('minReadingSpeed: zero side ignored', () {
      final local = [_stat(minReadingSpeed: 0)];
      final remote = [_stat(minReadingSpeed: 200)];
      final merged = mergeStatistics(local, remote, StatisticsSyncMode.merge);
      expect(merged.first.minReadingSpeed, 200);
    });

    test('same date takes max of maxReadingSpeed', () {
      final local = [_stat(maxReadingSpeed: 400)];
      final remote = [_stat(maxReadingSpeed: 500)];
      final merged = mergeStatistics(local, remote, StatisticsSyncMode.merge);
      expect(merged.first.maxReadingSpeed, 500);
    });

    test('same date takes max of lastStatisticModified', () {
      final local = [_stat(lastStatisticModified: 1000)];
      final remote = [_stat(lastStatisticModified: 2000)];
      final merged = mergeStatistics(local, remote, StatisticsSyncMode.merge);
      expect(merged.first.lastStatisticModified, 2000);
    });

    test('replace mode returns external stats entirely', () {
      final local = [_stat(dateKey: '2026-01-01', charactersRead: 9999)];
      final remote = [_stat(dateKey: '2026-01-02', charactersRead: 100)];
      final merged = mergeStatistics(local, remote, StatisticsSyncMode.replace);
      expect(merged.length, 1);
      expect(merged.first.dateKey, '2026-01-02');
    });

    test('two-device scenario: both read same day, no data lost', () {
      final deviceA = [
        _stat(charactersRead: 2000, readingTimeSec: 1800, maxReadingSpeed: 400),
      ];
      final deviceB = [
        _stat(charactersRead: 3000, readingTimeSec: 2400, maxReadingSpeed: 500),
      ];
      final merged = mergeStatistics(
        deviceA,
        deviceB,
        StatisticsSyncMode.merge,
      );
      expect(merged.first.charactersRead, 3000);
      expect(merged.first.readingTimeSec, 2400);
      expect(merged.first.maxReadingSpeed, 500);
    });
  });
  group('ッツ completion record', () {
    TtuStatistics completed(int modified) =>
        TtuStatistics.fromJson(<String, dynamic>{
          ..._stat(lastStatisticModified: modified).toJson(),
          'completedBook': 1,
          'completedData': <String, dynamic>{'lastStatisticModified': modified},
        });

    test('completion fields survive a JSON round trip', () {
      final TtuStatistics stat = completed(5000);
      expect(stat.marksBookCompleted, isTrue);
      final TtuStatistics again = TtuStatistics.fromJson(stat.toJson());
      expect(again.completedBook, 1);
      expect(again.completedData?.toJson(), <String, dynamic>{
        'lastStatisticModified': 5000,
      });
    });

    test('unknown fields on a completion snapshot survive sync', () {
      final Map<String, Object?> snapshot = <String, Object?>{
        'lastStatisticModified': 42,
        'extension': <Object?>[false, null, 'future'],
      };
      final TtuStatistics stat = TtuStatistics.fromJson(<String, dynamic>{
        ..._stat().toJson(),
        'completedData': snapshot,
      });
      expect(stat.completedData?.lastStatisticModified, 42);
      expect(stat.toJson()['completedData'], snapshot);
    });

    test('records without the fields stay without them', () {
      final Map<String, dynamic> json = _stat().toJson();
      expect(json.containsKey('completedBook'), isFalse);
      expect(json.containsKey('completedData'), isFalse);
      expect(TtuStatistics.fromJson(json).marksBookCompleted, isFalse);
    });

    test('merge keeps the completion mark from either side', () {
      for (final bool remoteHasMark in <bool>[true, false]) {
        final TtuStatistics marked = completed(1000);
        final TtuStatistics plain = _stat(
          charactersRead: 2000,
          lastStatisticModified: 2000,
        );
        final List<TtuStatistics> merged = mergeStatistics(
          <TtuStatistics>[remoteHasMark ? plain : marked],
          <TtuStatistics>[remoteHasMark ? marked : plain],
          StatisticsSyncMode.merge,
        );
        expect(merged, hasLength(1));
        expect(merged.first.charactersRead, 2000);
        expect(merged.first.marksBookCompleted, isTrue);
        expect(merged.first.completedData?.lastStatisticModified, 1000);
      }
    });
  });
}
