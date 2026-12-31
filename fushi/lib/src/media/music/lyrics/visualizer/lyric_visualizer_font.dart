/// 歌词动画的字体：主字族 + 缺字回退链。样式直接用 `TextPainter` 画字、不继承
/// `DefaultTextStyle`，字体一律从 `LyricVisualizerContext.font` 取，不自己读主题。
/// 字重也经它换算（[LyricVisualizerFont.weight]）：同一个字重在不同字体上粗细不同。
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, immutable, listEquals, mapEquals;
import 'package:flutter/painting.dart' show FontWeight, TextStyle;
import 'package:fushi/src/models/content_font_chain.dart';

/// 字族 + 回退链；都为空 = 引擎默认字体。
@immutable
class LyricVisualizerFont {
  const LyricVisualizerFont({
    this.family,
    this.fallback,
    this.thinYuGothic = false,
    this.coverage,
  });

  /// 界面文字样式里的字体。界面字体链不会落到游ゴシック Regular。
  LyricVisualizerFont.ofStyle(TextStyle style)
    : family = style.fontFamily,
      fallback = style.fontFamilyFallback,
      thinYuGothic = false,
      coverage = null;

  /// 正文字体：用户选的 [customFamilies] 在前，后接内容语言 [languageTag] 的系统字体链。
  /// [coverage] 是本机字体清单，用来判断日文会不会落到游ゴシック。空链 = null。
  static LyricVisualizerFont? ofContent({
    required String? languageTag,
    required TargetPlatform platform,
    required SystemFontCoverage? coverage,
    List<String> customFamilies = const <String>[],
  }) {
    final List<String> chain = contentFontFamilies(
      languageTag: languageTag,
      platform: platform,
      customFamilies: customFamilies,
    );
    if (chain.isEmpty) return null;
    return LyricVisualizerFont(
      family: chain.first,
      fallback: chain.length < 2 ? null : chain.sublist(1),
      thinYuGothic: contentUsesThinYuGothic(
        languageTag: languageTag,
        platform: platform,
        systemFamilies: chain,
        coverage: coverage,
        customFamilies: customFamilies,
      ),
      coverage: coverage,
    );
  }

  static const LyricVisualizerFont none = LyricVisualizerFont();

  final String? family;
  final List<String>? fallback;

  /// 日文会落到 Windows 的游ゴシック Regular（400 笔画极细，见 [contentUsesThinYuGothic]）。
  final bool thinYuGothic;

  /// 本机字体清单，[withFamily] 换主字族时重新判定 [thinYuGothic] 用；null = 未知。
  final SystemFontCoverage? coverage;

  /// 用这份字体画 [requested] 字重时实际该用的字重。歌词动画里的字重都从这里出，排版、
  /// 绘制、命中才是同一个。
  FontWeight weight(FontWeight requested) =>
      contentTextWeight(requested, thinYuGothic: thinYuGothic);

  /// [style] 的字重换算成实际字重；没写字重的原样返回（由使用处继承或给默认值）。
  TextStyle applyWeight(TextStyle style) {
    final FontWeight? requested = style.fontWeight;
    return requested == null
        ? style
        : style.copyWith(fontWeight: weight(requested));
  }

  /// 换主字族（主题指定的）：原来的字体接在它后面，本机没有或缺字时落回去。它自己能画日文
  /// 时，字就不再落到后面的游ゴシック。
  LyricVisualizerFont withFamily(String? next) => next == null
      ? this
      : LyricVisualizerFont(
          family: next,
          fallback: family == null ? fallback : <String>[family!, ...?fallback],
          thinYuGothic:
              thinYuGothic && !(coverage?[next.trim().toLowerCase()] ?? false),
          coverage: coverage,
        );

  TextStyle get style =>
      TextStyle(fontFamily: family, fontFamilyFallback: fallback);

  /// 排版缓存键的一部分。
  String get key =>
      <String>[family ?? '', ...?fallback, if (thinYuGothic) '+thin'].join(',');

  @override
  bool operator ==(Object other) =>
      other is LyricVisualizerFont &&
      other.family == family &&
      listEquals(other.fallback, fallback) &&
      other.thinYuGothic == thinYuGothic &&
      mapEquals(other.coverage, coverage);

  @override
  int get hashCode => Object.hash(
    family,
    fallback == null ? null : Object.hashAll(fallback!),
    thinYuGothic,
  );
}
