import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_image_pause.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi_core/fushi_core.dart';

// 拍板台 SKqOPc00k6（所有者 2026-12-09 选 a）：有声书「图片暂停」从按书保存改成完全全局。
//   1) 真相源是一条登记过的全局偏好（随 Profile、可同步），读出规整进 0–60；
//   2) 逐书列冻结：全局键没写过时，启动接续最近改过设置的那本书的值，之后不再看逐书列；
//   3) 新键不落在 v183 退役的逐书键族前缀里（写退役键族直接抛）。
FushiDatabase _testDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

Future<void> _writeLegacy(
  FushiDatabase db,
  String key,
  int? sec,
  int updatedAt,
) => db
    .into(db.audiobookPlaybackSettings)
    .insertOnConflictUpdate(
      AudiobookPlaybackSettingsCompanion.insert(
        progressKey: key,
        imagePauseSec: Value<int?>(sec),
        updatedAt: updatedAt,
      ),
    );

void main() {
  late FushiDatabase db;
  late PreferencesRepository repo;

  setUp(() async {
    db = _testDb();
    repo = PreferencesRepository(db);
    await repo.loadFromDb();
  });

  tearDown(() async {
    await db.close();
  });

  test('全局键登记在偏好登记表：随 Profile 的设置，不撞退役逐书键族', () {
    expect(
      kFushiPrefRegistry.keyNamed(kAudiobookImagePauseSecPref.name),
      same(kAudiobookImagePauseSecPref),
    );
    expect(kAudiobookImagePauseSecPref.policy, PrefPolicy.profile);
    expect(kAudiobookImagePauseSecPref.kind, PrefKind.setting);
    expect(
      kAudiobookImagePauseSecPref.name.startsWith('audiobook_image_pause_'),
      isFalse,
      reason: '那是 v183 退役的逐书键族前缀，写进去直接抛',
    );
  });

  test('没写过 = 关；写入规整进 0–60 并跨 reload 持久化', () async {
    expect(repo.audiobookImagePauseSec, kAudiobookImagePauseSecDefault);
    expect(kAudiobookImagePauseSecDefault, 0);
    await repo.setAudiobookImagePauseSec(12);
    expect(repo.audiobookImagePauseSec, 12);
    await repo.setAudiobookImagePauseSec(999);
    expect(repo.audiobookImagePauseSec, kAudiobookImagePauseSecMax);
    final PreferencesRepository reloaded = PreferencesRepository(db);
    await reloaded.loadFromDb();
    expect(reloaded.audiobookImagePauseSec, kAudiobookImagePauseSecMax);
  });

  group('启动接续逐书时代的值（settleAudiobookImagePauseGlobal）', () {
    test('取最近改过设置的那本书的值写成全局值', () async {
      await _writeLegacy(db, 'old', 12, 100);
      await _writeLegacy(db, 'newest', 8, 300);
      await _writeLegacy(db, 'unset', null, 400);

      await repo.settleAudiobookImagePauseGlobal(AudiobookStateStore(db));

      expect(repo.audiobookImagePauseSec, 8);
      final PreferencesRepository reloaded = PreferencesRepository(db);
      await reloaded.loadFromDb();
      expect(reloaded.audiobookImagePauseSec, 8, reason: '已落盘，不是只在内存里');
    });

    test('没有任何书设过：不写全局键，按出厂默认读', () async {
      await _writeLegacy(db, 'unset', null, 400);
      await repo.settleAudiobookImagePauseGlobal(AudiobookStateStore(db));
      expect(repo.core.containsKey(kAudiobookImagePauseSecPref.name), isFalse);
      expect(repo.audiobookImagePauseSec, 0);
    });

    test('全局键已写过：不再看逐书列（包括显式关掉的 0）', () async {
      await repo.setAudiobookImagePauseSec(0);
      await _writeLegacy(db, 'book', 15, 500);
      await repo.settleAudiobookImagePauseGlobal(AudiobookStateStore(db));
      expect(repo.audiobookImagePauseSec, 0);
    });
  });
}
