import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:material_color_utilities/material_color_utilities.dart';

/// 有声书正文「当前句」的最终外观：底色 + 字色。
///
/// [text] 为 null 表示不改字色（沿用正文 / 书籍原色，即历史行为）。
typedef AudioHighlightStyle = ({Color background, Color? text});

/// 关底色退回字色在纸色上的最低 WCAG AA 对比度。
const double _kMinTextContrast = 4.5;

/// 低于此彩度视为接近中性灰，在普通正文里看不出区分；改借主题强调色相。
const double _kMinChroma = 12.0;

/// 调暗 / 调亮淡底色为字色时的目标最小彩度，避免调完变成接近正文的暗灰 / 浅灰。
const double _kFallbackMinChroma = 40.0;

/// WCAG 上与纯黑 / 纯白对比度相等的相对亮度分界（`sqrt(1.05 * 0.05) - 0.05`）。
/// 纸色高于它往深调、低于它往浅调，数学上保证任意纸色都能达到 ≥ 4.5:1。
const double _kEqualContrastLuminance = 0.1791287847;

/// 把三项偏好解析成当前句外观（纯函数，正文 CSS 与测试共用）。
///
/// - [highlight]：主题 / 用户设的当前句高亮色（`audio_highlight_color` 或主题派生）。
/// - [showBackground]：`audio_highlight_background`；关 = 不铺底色。
/// - [customTextColor]：`audio_highlight_text_color`（ARGB，`0` = 未设）。
/// - [pageBackground]：当前阅读纸色；传入后关底色退回字色会保证落在纸色上达到
///   WCAG AA（≥ 4.5:1）可读对比度——默认 M3E / 纸色预设的 [highlight] 本来是为半透明
///   底色设计的极浅 / 极暗容器色，直接去透明当字色会贴近纸色、几乎看不清。
/// - [fallbackAccent]：[highlight] 本身接近无彩色（灰 / 黑 / 白）时借用的强调色相
///   （如主题链接色），避免退回字色与中性正文撞色。
AudioHighlightStyle resolveAudioHighlightStyle({
  required Color highlight,
  required bool showBackground,
  required int customTextColor,
  Color? pageBackground,
  Color? fallbackAccent,
}) {
  final Color? custom = customTextColor == 0 ? null : Color(customTextColor);
  final Color? text =
      custom ??
      (showBackground
          ? null
          : pageBackground == null
          ? highlight.withValues(alpha: 1)
          : _readableFallbackTextColor(
              highlight: highlight,
              pageBackground: pageBackground,
              fallbackAccent: fallbackAccent,
            ));
  return (
    background: showBackground ? highlight : const Color(0x00000000),
    text: text,
  );
}

Color _readableFallbackTextColor({
  required Color highlight,
  required Color pageBackground,
  Color? fallbackAccent,
}) {
  final Color opaque = highlight.withValues(alpha: 1);
  final Color opaqueBg = pageBackground.withValues(alpha: 1);
  final Hct hct = Hct.fromInt(opaque.toARGB32());

  // 已经是高彩度且在当前纸色上清晰可读的高亮色（例如用户手动挑的深蓝 / 亮橙）：直接沿用。
  if (hct.chroma >= _kMinChroma &&
      _contrastRatio(opaque, opaqueBg) >= _kMinTextContrast) {
    return opaque;
  }

  final double hue;
  final double chroma;
  final double baseTone;
  if (hct.chroma >= _kMinChroma) {
    hue = hct.hue;
    chroma = math.max(hct.chroma, _kFallbackMinChroma);
    baseTone = hct.tone;
  } else if (fallbackAccent != null) {
    final Hct acc = Hct.fromInt(fallbackAccent.withValues(alpha: 1).toARGB32());
    hue = acc.hue;
    chroma = acc.chroma >= _kMinChroma
        ? math.max(acc.chroma, _kFallbackMinChroma)
        : acc.chroma;
    baseTone = acc.tone;
  } else {
    hue = hct.hue;
    chroma = hct.chroma;
    baseTone = hct.tone;
  }

  final bool darkPaper = opaqueBg.computeLuminance() < _kEqualContrastLuminance;
  double tone = darkPaper
      ? math.max(baseTone, 70.0).clamp(0.0, 100.0)
      : math.min(baseTone, 48.0).clamp(0.0, 100.0);
  Color candidate = Color(Hct.from(hue, chroma, tone).toInt());
  while (_contrastRatio(candidate, opaqueBg) < _kMinTextContrast &&
      (darkPaper ? tone < 100.0 : tone > 0.0)) {
    tone = (darkPaper ? tone + 2.0 : tone - 2.0).clamp(0.0, 100.0);
    candidate = Color(Hct.from(hue, chroma, tone).toInt());
  }
  return candidate;
}

double _contrastRatio(Color a, Color b) {
  final double la = a.computeLuminance();
  final double lb = b.computeLuminance();
  final double hi = math.max(la, lb);
  final double lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}
