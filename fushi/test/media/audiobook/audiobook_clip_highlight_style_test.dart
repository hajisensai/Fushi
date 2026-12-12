import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_layout.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_webview_render.dart';

/// TODO-1013 守卫：收藏句/选区「导出片段」的画面必须复刻有声书「逐句高亮跟随」
/// 样式——把 `AudiobookClipTextLayout.highlight`（= `ReaderThemeColors.sasayaki`，与
/// 阅读器正文 `::highlight(fushi-sasayaki)` 同一真相源）当整句背景衬底涂在文字之下。
///
/// 画面已统一由 HTML 渲染（横排 / 竖排同一路径），原先「真跑 Flutter 离屏管线取像素」
/// 的断言改为断言生成的 HTML：`.clip-cue.current` 的 background-color 就是 highlight，
/// 且换高亮色时 HTML 跟着变（证明 highlight 真穿到渲染、不是写死）。
void main() {
  AudiobookClipTextLayout layoutWith({
    required bool vertical,
    required Color highlight,
  }) {
    return computeClipTextLayout(
      textLength: 6,
      baseFontSize: 22,
      vertical: vertical,
      lineHeight: 1.6,
      background: const Color(0xFF101010),
      foreground: const Color(0xFFF0F0F0),
      highlight: highlight,
      width: 160,
      height: 240,
    );
  }

  String htmlFor({required bool vertical, required Color highlight}) {
    return buildAudiobookClipHtml(
      segments: const <AudiobookClipTextSegment>[
        AudiobookClipTextSegment(text: '僕は学校へ'),
      ],
      layout: layoutWith(vertical: vertical, highlight: highlight),
    );
  }

  /// `.clip-cue.current { ... }` 规则体。
  String currentRule(String html) {
    final Match? m = RegExp(
      r'\.clip-cue\.current\s*\{([^}]*)\}',
    ).firstMatch(html);
    expect(m, isNotNull, reason: 'current-sentence rule must exist');
    return m!.group(1)!;
  }

  for (final bool vertical in <bool>[false, true]) {
    final String mode = vertical ? 'vertical' : 'horizontal';

    test('$mode clip paints the sentenceAudioHighlight wash behind the '
        'current sentence', () {
      // 醒目品红：不透明 -> rgba(255,0,255,1.00)。
      final String html = htmlFor(
        vertical: vertical,
        highlight: const Color(0xFFFF00FF),
      );
      expect(
        currentRule(html),
        contains('background-color: rgba(255,0,255,1.00)'),
        reason: '导出画面必须把 highlight 画成整句背景衬底。',
      );
    });

    test('$mode highlight wash tracks the input color (not hardcoded)', () {
      final String html = htmlFor(
        vertical: vertical,
        highlight: const Color(0xFF00FFFF),
      );
      expect(currentRule(html), contains('rgba(0,255,255,1.00)'));
      expect(
        html.contains('rgba(255,0,255,1.00)'),
        isFalse,
        reason: '衬底色不是写死的品红——换成青后不该再出现品红。',
      );
    });
  }
}
