import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/tts/tts_resume_store.dart';
import 'package:test/test.dart';

/// TTS 朗读断点（F5b 起存 `tts_resume_points`，取代 `tts_resume_<bookKey>` 偏好键）。
void main() {
  late FushiDatabase db;
  late TtsResumeStore store;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    store = TtsResumeStore(db);
  });

  tearDown(() => db.close());

  test('每本书一个断点，整行覆盖', () async {
    expect(await store.load('book1'), isNull);
    await store.save(
      'book1',
      const TtsResumePoint(
        section: 2,
        matchStart: 120,
        offsetMs: 3456,
        audioKey: 'abc',
      ),
    );
    final TtsResumePoint r = (await store.load('book1'))!;
    expect(r.section, 2);
    expect(r.matchStart, 120);
    expect(r.offsetMs, 3456);
    expect(r.audioKey, 'abc');
    expect(await store.load('book2'), isNull);

    await store.save(
      'book1',
      const TtsResumePoint(
        section: 3,
        matchStart: 0,
        offsetMs: 0,
        audioKey: 'def',
      ),
    );
    final TtsResumePoint again = (await store.load('book1'))!;
    expect(again.section, 3);
    expect(again.audioKey, 'def');
  });

  test('写退役的旧偏好键直接抛错（不留双轨）', () async {
    await expectLater(
      db.setPref('tts_resume_book1', 's:{}'),
      throwsA(isA<StateError>()),
    );
  });
}
