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

  test('阅读器不再弹「Anki 笔记类型没映射句子音频」（没人要的音频根本不抽）', () {
    final String src = File(
      'lib/src/pages/implementations/reader_fushi/mining.part.dart',
    ).readAsStringSync();
    expect(src.contains('card_mined_unmapped_sentence_audio_field'), isFalse);
  });
}
