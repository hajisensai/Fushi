import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/models/preference_keys.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/fake_anki_repository.dart';

/// 反馈 6ofWIkd6O1 / AZeE3s35vj（BUG-6006）：有声书指定配置后，查词 / 制卡发音的兜底声音要跟着
/// 那份配置走。兜底声音是按配置停放的设备本地键，作品会话覆盖层接管它：会话内读绑定配置的
/// 停放值、写入落到它的停放键，全局 live 值不动；所有消费方照常经 `prefsRepo` 读。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase db;
  late ProfileRepository repo;
  late ProfileViewModel vm;
  late int boundId;
  late String parkedKey;
  final WorkProfileScope scope = WorkProfileScope.instance;
  final Object reader = Object();

  setUp(() async {
    scope.debugReset();
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = ProfileRepository(db, FakeAnkiRepository());
    vm = ProfileViewModel(repo, () async {}, ProfileDraftCoordinator());
    await vm.stream.firstWhere(
      (ProfileUiState s) => !s.isLoading && s.profiles.isNotEmpty,
    );
    boundId = await repo.createProfile('bound');
    await repo.setBookProfile('book-bound', boundId);
    parkedKey =
        '$kMiningTtsFallbackVoiceProfilePrefKeyPrefix'
        '${await db.profileUidOf(boundId)}';
    await db.setPref(kMiningTtsFallbackVoicePref, PrefCodec.encode('system'));
  });

  tearDown(() async {
    scope.debugReset();
    vm.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await db.close();
  });

  Future<void> openBook() => vm.enterWorkSession(
    owner: reader,
    bookUid: 'book-bound',
    mediaType: ProfileMediaKind.audiobook,
  );

  test('随作品走的停放键都是按配置停放的设备本地键，且不是作品级键', () {
    for (final String key in WorkProfileScope.workParkedDeviceLocalPrefKeys) {
      expect(
        ProfileRepository.perProfileDeviceLocalPrefs.containsKey(key),
        isTrue,
        reason: key,
      );
      expect(WorkProfileScope.isWorkScopedPrefKey(key), isFalse, reason: key);
      expect(WorkProfileScope.coversPrefKey(key), isTrue, reason: key);
    }
  });

  test('不同作品会话各自记录语言映射，不改全局通用声音', () async {
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    await openBook();
    await setTtsLanguageVoice(
      prefs,
      'ja',
      const MiningTtsFallbackVoice.preset('speaker'),
    );
    expect(
      lookupTtsFallbackVoiceOf(prefs, lookupLanguage: 'ja-JP'),
      const MiningTtsFallbackVoice.preset('speaker'),
    );
    vm.leaveWorkSession(reader);
    expect(
      lookupTtsFallbackVoiceOf(prefs, lookupLanguage: 'ja-JP'),
      const MiningTtsFallbackVoice.system(),
    );
    await openBook();
    expect(
      lookupTtsFallbackVoiceOf(prefs, lookupLanguage: 'ja-JP'),
      const MiningTtsFallbackVoice.preset('speaker'),
    );
    vm.leaveWorkSession(reader);
  });

  test('例句声音同样按作品停放：离开作品读回全局，再打开还在', () async {
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    const MiningTtsFallbackVoice voice = MiningTtsFallbackVoice.preset('s');
    const MiningTtsFallbackVoice japanese = MiningTtsFallbackVoice.system();
    await openBook();
    await setMiningTtsFallbackVoice(prefs, voice, use: TtsVoiceUse.sentence);
    await setTtsLanguageVoice(prefs, 'ja', japanese, use: TtsVoiceUse.sentence);
    vm.leaveWorkSession(reader);
    expect(
      miningSentenceTtsVoiceOf(prefs, contentLanguage: 'ja'),
      const MiningTtsFallbackVoice.none(),
    );
    await openBook();
    expect(miningSentenceTtsVoiceOf(prefs, contentLanguage: null), voice);
    expect(miningSentenceTtsVoiceOf(prefs, contentLanguage: 'ja'), japanese);
    vm.leaveWorkSession(reader);
  });

  test('会话内读绑定配置停放的兜底声音、改动写进它的停放键，离开读回全局', () async {
    await db.setPref(parkedKey, PrefCodec.encode('preset:en'));
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    expect(
      lookupTtsFallbackVoiceOf(prefs, lookupLanguage: 'ja'),
      const MiningTtsFallbackVoice.system(),
    );

    await openBook();
    expect(
      lookupTtsFallbackVoiceOf(prefs, lookupLanguage: 'ja'),
      const MiningTtsFallbackVoice.preset('en'),
      reason: '查词兜底跟作品配置',
    );
    expect(
      miningTtsFallbackVoiceOf(prefs, contentLanguage: null),
      const MiningTtsFallbackVoice.preset('en'),
      reason: '制卡兜底同一个键',
    );

    await setMiningTtsFallbackVoice(
      prefs,
      const MiningTtsFallbackVoice.preset('ja'),
    );
    expect(
      lookupTtsFallbackVoiceOf(prefs, lookupLanguage: 'ja'),
      const MiningTtsFallbackVoice.preset('ja'),
      reason: '会话内改了立即生效',
    );
    expect(await db.getPref(parkedKey), PrefCodec.encode('preset:ja'));
    expect(
      await db.getPref(kMiningTtsFallbackVoicePref),
      PrefCodec.encode('system'),
      reason: '全局 live 值不动',
    );

    vm.leaveWorkSession(reader);
    expect(
      lookupTtsFallbackVoiceOf(prefs, lookupLanguage: 'ja'),
      const MiningTtsFallbackVoice.system(),
    );
  });

  test('绑定配置停放空串 = 没选过：会话内查词不兜底', () async {
    await db.setPref(parkedKey, '');
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();

    await openBook();
    expect(lookupTtsFallbackVoiceOf(prefs, lookupLanguage: 'ja'), isNull);
    vm.leaveWorkSession(reader);
    expect(
      lookupTtsFallbackVoiceOf(prefs, lookupLanguage: 'ja'),
      const MiningTtsFallbackVoice.system(),
    );
  });

  test('绑定配置没停放过：沿用 live 值（与切过去的行为一致）', () async {
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();

    await openBook();
    expect(
      lookupTtsFallbackVoiceOf(prefs, lookupLanguage: 'ja'),
      const MiningTtsFallbackVoice.system(),
    );
  });
}
