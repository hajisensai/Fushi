import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

StudySegmentsCompanion _segment(String uid, String kind, String key) =>
    StudySegmentsCompanion.insert(
      uid: uid,
      deviceId: 'd',
      mediaKind: kind,
      mediaKey: key,
      title: key,
      startAt: 1000,
      endAt: 2000,
      dateKey: '2026-12-23',
      hour: 9,
      durationMs: const Value<int>(1000),
      updatedAt: 2000,
    );

/// 聚合同步的收取条件标记按它判「哪些上锁曲目不对外发」：漏一种来源，对端会一直沿用旧裁决。
void main() {
  test('段与段墓碑里的媒体键都算、去重、只取这一种媒体', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.upsertStudySegment(_segment('1', kActivityMediaMusic, 'a'));
    await db.upsertStudySegment(_segment('2', kActivityMediaMusic, 'a'));
    await db.upsertStudySegment(_segment('3', kActivityMediaBook, 'book'));
    await db.applyStudySegmentTombstone(
      mediaKind: kActivityMediaMusic,
      mediaKey: 'gone',
      deletedAt: 5000,
    );
    expect(await db.getStudySyncMediaKeys(kActivityMediaMusic), <String>{
      'a',
      'gone',
    });
  });
}
