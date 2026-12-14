import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 反馈 fvCxyVxE9l：句子音频抽取要重编码（制卡慢的大头），落点没有字段引用
/// `{sentence-audio}` 时抽出来也无处可放。判据只住在 `BaseAnkiRepository.wantsSentenceAudio`
/// 一处（含「不要音频」覆盖项；落复习读复习笔记类型自己的映射）。
///
/// 这些入口都会裁句子音频，必须问这一处，不能各自只看 `omitAudio`——否则「只看
/// 不要音频」这类写法会在新入口里长回来。
void main() {
  const List<String> entries = <String>[
    'lib/src/pages/implementations/reader_fushi/mining.part.dart',
    'lib/src/pages/implementations/music/music_lyrics_page.dart',
    'lib/src/media/manga/reader/page/manga_lookup_mining_controller.dart',
    'lib/src/mining/cross_app_audio/cross_app_audio_capture.dart',
  ];

  for (final String path in entries) {
    test('$path 经 wantsSentenceAudio 判定要不要句子音频', () {
      final String src = File(path).readAsStringSync();
      expect(src, contains('wantsSentenceAudio('));
      expect(
        src.contains('!(overrides?.omitAudio ?? false)'),
        isFalse,
        reason: '不要只看 omitAudio：落点没字段要时同样不该抽',
      );
    });
  }

  // PR #5223 审查：覆写按被覆写笔记自己的类型渲染并写回全部字段。判据不带上那条笔记就会
  // 按当前落点的类型判——落点类型不要句子音频时，原卡的句子音频被写空。会裁句子音频又会
  // 覆写的入口必须把被覆写的笔记交给判据。
  const List<String> overwriteEntries = <String>[
    'lib/src/pages/implementations/reader_fushi/mining.part.dart',
    'lib/src/pages/implementations/music/music_lyrics_page.dart',
    'lib/src/media/manga/reader/page/manga_lookup_mining_controller.dart',
    'lib/src/pages/implementations/dictionary_page_mixin.dart',
    'lib/src/lookup/overlay_bridge_handlers.dart',
  ];

  for (final String path in overwriteEntries) {
    test('$path 覆写时把被覆写的笔记交给判据', () {
      final String src = File(path).readAsStringSync();
      expect(src, contains('updateMinedNote('), reason: '前提：这个入口会覆写');
      expect(src, contains('ExistingNoteTarget.note('));
    });
  }

  // 回到出处改卡同理：候选字段按出处笔记自己的类型渲染，判据问回看会话。
  for (final String path in <String>[
    'lib/src/pages/implementations/reader_fushi/mining.part.dart',
    'lib/src/media/manga/reader/page/manga_lookup_mining_controller.dart',
  ]) {
    test('$path 回到出处改卡时问回看会话要不要句子音频', () {
      final String src = File(path).readAsStringSync();
      expect(
        RegExp(r'review(Session)?\.wantsSentenceAudio\(').hasMatch(src),
        isTrue,
      );
    });
  }

  test('阅读器不再弹「Anki 笔记类型没映射句子音频」（没人要的音频根本不抽）', () {
    final String src = File(
      'lib/src/pages/implementations/reader_fushi/mining.part.dart',
    ).readAsStringSync();
    expect(src.contains('card_mined_unmapped_sentence_audio_field'), isFalse);
  });
}
