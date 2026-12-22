import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_choice.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

/// 声音选择弹窗只有一套推导：条目经 [ttsVoiceChoiceOption]，对话框带
/// [ttsVoiceChoiceSearch]。漏了哪一处，那里的声音就搜不到。
void main() {
  test('every voice picker goes through the shared option and search', () {
    // `FushiChoiceOption(value: …preset.id` / `(value: p.id, label: …声音名)`。
    final RegExp handmade = RegExp(
      r'FushiChoiceOption<[^>]+>\(\s*value:[^,]*(?:\bpreset\.id|\bp\.id)\b',
    );
    final List<String> offenders = <String>[];
    int users = 0;
    for (final FileSystemEntity file in Directory(
      'lib/src',
    ).listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final String path = file.path.replaceAll(r'\', '/');
      if (path.endsWith('/tts_voice_choice.dart')) continue;
      final String source = file.readAsStringSync();
      if (!source.contains('TtsVoicePreset')) continue;
      if (handmade.hasMatch(source)) offenders.add('$path: hand-made option');
      if (!source.contains('ttsVoiceChoiceOption')) continue;
      users++;
      final bool opensDialog = source.contains(
        RegExp(r'showFushi(Multi)?ChoiceDialog<String>\('),
      );
      if (opensDialog && !source.contains('ttsVoiceChoiceSearch()')) {
        offenders.add('$path: picker without search');
      }
      if (opensDialog && !source.contains('ttsVoiceChoiceGroups(')) {
        offenders.add('$path: picker without groups');
      }
    }
    expect(offenders, isEmpty);
    expect(users, greaterThanOrEqualTo(5));
  });

  test('retry voices keep their order and append new picks', () {
    TtsVoicePreset voice(String id) =>
        TtsVoicePreset(id: id, providerId: 'edge', name: id);
    expect(
      ttsRetryVoicesAfterPick(
        current: <String>['c', 'a'],
        picked: <String>{'a', 'b', 'c', 'd'},
        presets: <TtsVoicePreset>[
          for (final String i in 'abcd'.split('')) voice(i),
        ],
      ),
      <String>['c', 'a', 'b', 'd'],
    );
    expect(
      ttsRetryVoicesAfterPick(
        current: <String>['c', 'a'],
        picked: <String>{'a'},
        presets: <TtsVoicePreset>[voice('a'), voice('c')],
      ),
      <String>['a'],
    );
  });
}
