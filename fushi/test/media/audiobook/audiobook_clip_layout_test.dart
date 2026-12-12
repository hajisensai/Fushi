import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_layout.dart';

/// 片段画面规格（纯数据 + 纯函数）守卫。
///
/// 历史：TODO-1071 / BUG-490 原来守「Flutter 离屏栅格化返 null」，TODO-1115 守
/// 「Flutter 逐句高亮帧」。Flutter 离屏渲染器已整体删除（横竖排统一走
/// `audiobook_clip_webview_render.dart` 的 HTML 渲染），对应的 widget / 源码守卫随之
/// 移除；渲染失败不得静默吞成 null 的约束改由
/// `audiobook_clip_vertical_webview_guard_test.dart` 的 `clipWebViewThrew` 守卫承接，
/// 逐句高亮由同文件与 `audiobook_clip_highlight_style_test.dart` 的 HTML 断言承接。
/// 这里只留布局纯函数与「Flutter 渲染器不回流」的守卫。
void main() {
  // 用户触发的原始文本：18 runes，拗音「ょ」开头。
  const String triggerText = 'ょっと面倒だったりする。今は尚更だ。';

  AudiobookClipTextLayout layoutFor({
    required bool vertical,
    AudiobookClipFurigana? furigana,
    int textLength = 18,
  }) {
    return furigana == null
        ? computeClipTextLayout(
            textLength: textLength,
            baseFontSize: 22,
            vertical: vertical,
            lineHeight: 1.6,
            background: const Color(0xFF101010),
            foreground: const Color(0xFFF0F0F0),
            highlight: const Color(0x66FFCC00),
          )
        : computeClipTextLayout(
            textLength: textLength,
            baseFontSize: 22,
            vertical: vertical,
            lineHeight: 1.6,
            background: const Color(0xFF101010),
            foreground: const Color(0xFFF0F0F0),
            highlight: const Color(0x66FFCC00),
            furigana: furigana,
          );
  }

  test('computeClipTextLayout: 18-rune yoon-initial trigger stays sane '
      '(fontSize>0, horizontal landscape 1920x1080) (BUG-490 / TODO-1147)', () {
    expect(triggerText.runes.length, 18);
    final AudiobookClipTextLayout layout = layoutFor(vertical: false);
    expect(layout.fontSize, greaterThan(0));
    // TODO-1147：横排（vertical:false）默认横屏 1920×1080（像素总量与旧
    // 1080×1920 相同，防模糊不回退）。
    expect(layout.width, 1920);
    expect(layout.height, 1080);
  });

  test('computeClipTextLayout: vertical defaults to portrait 1080x1920', () {
    final AudiobookClipTextLayout layout = layoutFor(vertical: true);
    expect(layout.vertical, isTrue);
    expect(layout.width, 1080);
    expect(layout.height, 1920);
  });

  test('computeClipTextLayout: furigana defaults to shown and is carried '
      'through for both orientations', () {
    expect(layoutFor(vertical: false).furigana, AudiobookClipFurigana.shown);
    expect(layoutFor(vertical: true).furigana, AudiobookClipFurigana.shown);
    for (final bool vertical in <bool>[false, true]) {
      expect(
        layoutFor(
          vertical: vertical,
          furigana: AudiobookClipFurigana.hidden,
        ).furigana,
        AudiobookClipFurigana.hidden,
      );
      expect(
        layoutFor(
          vertical: vertical,
          furigana: AudiobookClipFurigana.dimmed,
        ).furigana,
        AudiobookClipFurigana.dimmed,
      );
    }
  });

  test('audiobookClipFuriganaFor maps reader furiganaMode; toggle is shown '
      '(a video cannot be tapped to reveal)', () {
    expect(audiobookClipFuriganaFor('off'), AudiobookClipFurigana.shown);
    expect(audiobookClipFuriganaFor('toggle'), AudiobookClipFurigana.shown);
    expect(audiobookClipFuriganaFor('dimmed'), AudiobookClipFurigana.dimmed);
    expect(audiobookClipFuriganaFor(' Dimmed '), AudiobookClipFurigana.dimmed);
    expect(audiobookClipFuriganaFor('hidden'), AudiobookClipFurigana.hidden);
    expect(audiobookClipFuriganaFor('HIDE'), AudiobookClipFurigana.hidden);
    expect(audiobookClipFuriganaFor('???'), AudiobookClipFurigana.shown);
    expect(audiobookClipFuriganaFor(''), AudiobookClipFurigana.shown);
  });

  test('source guard: layout file stays render-free (no Flutter raster '
      'renderer comes back, so furigana cannot be dropped again)', () {
    final File src = File('lib/src/media/audiobook/audiobook_clip_layout.dart');
    expect(
      src.existsSync(),
      isTrue,
      reason: 'run tests from fushi/ package root',
    );
    final String code = src.readAsStringSync();
    for (final String banned in <String>[
      'renderAudiobookClipTextToPng',
      'renderAudiobookClipFrames(',
      'RepaintBoundary(',
      'toImage(',
    ]) {
      expect(
        code.contains(banned),
        isFalse,
        reason:
            '$banned: Flutter text cannot lay out ruby; all clip frames '
            'render through the HTML path',
      );
    }
    expect(
      File(
        'lib/src/media/audiobook/audiobook_clip_text_render.dart',
      ).existsSync(),
      isFalse,
      reason: 'the old Flutter raster renderer file must stay deleted',
    );
  });
}
