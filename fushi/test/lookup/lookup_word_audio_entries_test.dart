import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart'
    show MiningTtsFallbackVoice, setMiningTtsFallbackVoice;
import 'package:fushi/src/lookup/lookup_audio_playback.dart'
    show kLookupTtsFallbackAudioEntry, lookupWordAudioEntries;
import 'package:fushi/src/models/preferences_repository.dart';

import '../helpers/memory_prefs.dart';

/// BUG-5747：查词表面（app 内弹窗 / app 外查词窗 / 浏览器扩展）只在下发的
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
        lookupWordAudioEntries(enabledSources: const <String>[], prefs: prefs),
        isEmpty,
      );
      expect(
        lookupWordAudioEntries(
          enabledSources: const <String>['jpod101'],
          prefs: prefs,
        ),
        <String>['jpod101'],
      );
    });

    test('选了兜底声音：源全关也非空，兜底项排在源之后', () async {
      await setMiningTtsFallbackVoice(
        prefs,
        const MiningTtsFallbackVoice.preset('edge-zh'),
      );
      expect(
        lookupWordAudioEntries(enabledSources: const <String>[], prefs: prefs),
        <String>[kLookupTtsFallbackAudioEntry],
      );
      expect(
        lookupWordAudioEntries(
          enabledSources: const <String>['jpod101'],
          prefs: prefs,
        ),
        <String>['jpod101', kLookupTtsFallbackAudioEntry],
      );
    });

    test('选了「不使用」：没有兜底项', () async {
      await setMiningTtsFallbackVoice(
        prefs,
        const MiningTtsFallbackVoice.none(),
      );
      expect(
        lookupWordAudioEntries(enabledSources: const <String>[], prefs: prefs),
        isEmpty,
      );
    });
  });

  // 同类守卫：下发给查词表面的「能播什么」只能从 lookupWordAudioEntries 派生。
  // 直接下发 enabledAudioSources（BUG-5747 的写法）会让 ♪ 与兜底再次分叉。
  test(
    '守卫：每个 audioSourcesProvider 与 window.audioSources 都经 lookupWordAudioEntries',
    () {
      final RegExp provider = RegExp(
        r'audioSourcesProvider:\s*\(\)\s*=>\s*(\w+)',
      );
      final List<String> offenders = <String>[];
      int providers = 0;
      for (final FileSystemEntity entity in Directory(
        'lib',
      ).listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final String source = entity.readAsStringSync();
        for (final RegExpMatch m in provider.allMatches(source)) {
          providers++;
          if (m.group(1) != 'lookupWordAudioEntries') {
            offenders.add('${entity.path}: ${m.group(0)}');
          }
        }
      }
      expect(providers, greaterThanOrEqualTo(2), reason: '前置：扩展查词的两处装配都应被扫到');
      expect(offenders, isEmpty);

      final String injection = File(
        'lib/src/pages/implementations/popup_settings_injection.dart',
      ).readAsStringSync();
      expect(
        RegExp(
          r'audioSourcesJson = jsonEncode\(\s*lookupWordAudioEntries\(',
        ).hasMatch(injection),
        isTrue,
        reason: '弹窗注入的 window.audioSources 必须来自 lookupWordAudioEntries',
      );
    },
  );
}
