import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart'
    show MiningTtsFallbackVoice, setMiningTtsFallbackVoice;
import 'package:fushi/src/lookup/lookup_audio_playback.dart'
    show kLookupTtsFallbackAudioEntry, lookupWordAudioEntries;
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/memory_prefs.dart';

/// BUG-5944：查词表面（app 内弹窗 / app 外查词窗 / 浏览器扩展）只在下发的
/// `audioSources` 非空时渲染 ♪、触发自动朗读。以前下发的只有已启用音频源，源全关、
/// 只选了 TTS 兜底声音时兜底永远够不着。[lookupWordAudioEntries] 是这份列表的唯一
/// 来源，和单击 ♪ 走的 resolveLookupAudioUrl 同一个解析顺序。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late PreferencesRepository prefs;
  setUp(() async => prefs = (await openMemoryHost()).prefs);

  group('lookupWordAudioEntries', () {
    test('没碰过兜底设置：只有已启用音频源', () {
      expect(
        lookupWordAudioEntries(
          enabledSources: const <String>[],
          prefs: prefs,
          lookupLanguage: 'ja',
        ).entries,
        isEmpty,
      );
      expect(
        lookupWordAudioEntries(
          enabledSources: const <String>['jpod101'],
          prefs: prefs,
          lookupLanguage: 'ja',
        ).entries,
        <String>['jpod101'],
      );
    });

    test('选了兜底声音：源全关也非空，兜底项排在源之后', () async {
      await setMiningTtsFallbackVoice(
        prefs,
        const MiningTtsFallbackVoice.preset('edge-zh'),
      );
      expect(
        lookupWordAudioEntries(
          enabledSources: const <String>[],
          prefs: prefs,
          lookupLanguage: 'ja',
        ).entries,
        <String>[kLookupTtsFallbackAudioEntry],
      );
      expect(
        lookupWordAudioEntries(
          enabledSources: const <String>['jpod101'],
          prefs: prefs,
          lookupLanguage: 'ja',
        ).entries,
        <String>['jpod101', kLookupTtsFallbackAudioEntry],
      );
    });

    test('英语查词没碰过兜底设置：出厂带系统语音兜底项', () {
      expect(
        lookupWordAudioEntries(
          enabledSources: const <String>[],
          prefs: prefs,
          lookupLanguage: 'en',
        ).entries,
        <String>[kLookupTtsFallbackAudioEntry],
      );
    });

    test('英语查词手动选了「不使用」：手动设置优先，没有兜底项', () async {
      await setMiningTtsFallbackVoice(
        prefs,
        const MiningTtsFallbackVoice.none(),
      );
      expect(
        lookupWordAudioEntries(
          enabledSources: const <String>[],
          prefs: prefs,
          lookupLanguage: 'en',
        ).entries,
        isEmpty,
      );
    });

    test('选了「不使用」：没有兜底项', () async {
      await setMiningTtsFallbackVoice(
        prefs,
        const MiningTtsFallbackVoice.none(),
      );
      expect(
        lookupWordAudioEntries(
          enabledSources: const <String>[],
          prefs: prefs,
          lookupLanguage: 'ja',
        ).entries,
        isEmpty,
      );
    });
  });
}
