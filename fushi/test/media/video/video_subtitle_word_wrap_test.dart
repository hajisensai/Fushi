import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_overlay.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/shaped_lookup_text_test_helpers.dart';

AudioCue _cue(String text) {
  return AudioCue()
    ..bookKey = 'b'
    ..chapterHref = 'ch'
    ..sentenceIndex = 0
    ..textFragmentId = '#s1'
    ..text = text
    ..startMs = 0
    ..endMs = 5000
    ..audioFileIndex = 0;
}

VideoPlayerController _controllerWithCue(String text) {
  final VideoPlayerController c = VideoPlayerController();
  c.setCues(<AudioCue>[_cue(text)]);
  c.debugUpdateCueForPosition(100);
  return c;
}

/// 固定宽度容器里 pump overlay：宽度不足放整行时必须发生软换行。
Future<void> _pumpConstrained(
  WidgetTester tester,
  String text, {
  required double width,
  double fontSize = 20,
}) async {
  final VideoPlayerController c = _controllerWithCue(text);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: width,
            height: 600,
            child: VideoSubtitleOverlay(controller: c, fontSize: fontSize),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('BUG-1730 / BUG-6504 整段塑形字幕软换行：按词断拉丁与波斯语、逐字断 CJK', () {
    testWidgets('拉丁句：容器放不下整行但放得下每个单词 → 断行只发生在空格处', (WidgetTester tester) async {
      const String text = 'hello world again';
      await _pumpConstrained(tester, text, width: 200);

      final List<String> lines = shapedVisualLines(
        tester,
        within: find.byType(VideoSubtitleOverlay),
      );
      expect(lines.length, greaterThan(1), reason: '用例前提：容器宽不足放整行，必须发生软换行');
      final List<String> reassembled = <String>[];
      for (final String line in lines) {
        final String trimmed = line.trim();
        expect(trimmed, isNotEmpty);
        reassembled.addAll(trimmed.split(' '));
      }
      expect(reassembled, text.split(' '), reason: '断行只能发生在空格处，单词不得被拆开');
    });

    testWidgets('波斯语句：窄容器软换行不拆词，且每行仍按 RTL 排布', (WidgetTester tester) async {
      const String text = 'و تو رو مسئول همه کارا قرار داد';
      await _pumpConstrained(tester, text, width: 200);

      final List<String> lines = shapedVisualLines(
        tester,
        within: find.byType(VideoSubtitleOverlay),
      );
      expect(lines.length, greaterThan(1), reason: '容器宽不足放整行，必须换行');
      // 视觉行按 dx 从左往右拼出，故每行字序是逻辑序的反转；反转每行后应还原原词序列。
      final List<String> logicalWords = <String>[];
      for (final String visualLine in lines) {
        final String logical = visualLine.characters
            .toList()
            .reversed
            .join()
            .trim();
        expect(logical, isNotEmpty);
        logicalWords.addAll(logical.split(RegExp(r'\s+')));
      }
      expect(logicalWords, text.split(' '), reason: '波斯语软换行只能在词边界发生');
    });

    testWidgets('CJK 句：无空格仍逐字可断（≈libass WrapStyle 1）', (
      WidgetTester tester,
    ) async {
      const String text = 'こんにちは世界です';
      await _pumpConstrained(tester, text, width: 110);

      final List<String> lines = shapedVisualLines(
        tester,
        within: find.byType(VideoSubtitleOverlay),
      );
      expect(
        lines.length,
        greaterThan(1),
        reason: 'CJK 无空格行必须仍能逐字断行，不得因整段塑形退化成整行溢出',
      );
      expect(lines.join(), text, reason: '所有字符按原顺序在场');
    });

    testWidgets('不间断空格 NBSP 粘连两词不断开', (WidgetTester tester) async {
      const String text = 'hello world\u00A0again';
      await _pumpConstrained(tester, text, width: 260);

      final List<String> lines = shapedVisualLines(
        tester,
        within: find.byType(VideoSubtitleOverlay),
      );
      expect(lines.length, greaterThan(1));
      expect(
        lines.any((String l) => l.contains('world\u00A0again')),
        isTrue,
        reason: 'NBSP 连接的两个词应留在同一行',
      );
    });
  });
}
