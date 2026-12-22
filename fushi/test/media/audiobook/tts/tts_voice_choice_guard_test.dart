// tests-for-changes: fushi/lib/src/**

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_choice.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

import '../../../helpers/source_corpus.dart';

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
    for (final SourceFile file in dartSourcesUnder('lib/src')) {
      final String path = file.path;
      if (path.endsWith('/tts_voice_choice.dart')) continue;
      final String source = file.masked;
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

  test('every page that keeps a voice list listens to the preset store', () {
    // State 字段里留着清单快照（`_presets = …loadPresets()` / `ttsProductionPresets(`）。
    final RegExp snapshot = RegExp(
      r'\b_presets = (?:ttsProductionPresets\(|[\w.]*loadPresets\(\))',
    );
    final List<String> deaf = <String>[];
    int pages = 0;
    for (final SourceFile file in dartSourcesUnder('lib/src')) {
      final String source = file.masked;
      if (!source.contains('extends State<') || !snapshot.hasMatch(source)) {
        continue;
      }
      pages++;
      if (!source.contains(RegExp(r'[sS]tore\s*\.changes\s*\.listen\('))) {
        deaf.add(file.path);
      }
    }
    expect(deaf, isEmpty, reason: '删除能撤销：不听就一直停在删除之后的清单上');
    expect(pages, greaterThanOrEqualTo(3));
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
