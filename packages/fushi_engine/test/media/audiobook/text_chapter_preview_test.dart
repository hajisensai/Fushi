import 'dart:async';

import 'package:fushi_engine/media/audiobook/text_chapter_detector.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_preview.dart';
import 'package:test/test.dart';

void main() {
  test('预览与转换认的标题相同（含 BOM / CRLF）', () async {
    const String content = '\uFEFF第一章 起\r\n正文\r\n第二章 承\r\n正文';
    expect(
      await previewTextHeadings(content, rule: TextChapterRule.automatic),
      detectTextHeadings(textBookLines(content)),
    );
  });

  test('正则写错以 FormatException 结束', () async {
    await expectLater(
      previewTextHeadings('甲', rule: const TextChapterRule.custom('(')),
      throwsFormatException,
    );
  });

  test('灾难性回溯的正则到时间就停', () async {
    await expectLater(
      previewTextHeadings(
        '${'a' * 60}!',
        rule: const TextChapterRule.custom(r'^(a+)+$'),
        timeout: const Duration(milliseconds: 500),
      ),
      throwsA(isA<TimeoutException>()),
    );
  });
}
