/// 歌词动画的字体：主字族 + 缺字回退链。样式直接用 `TextPainter` 画字、不继承
/// `DefaultTextStyle`，字体一律从 `LyricVisualizerContext.font` 取，不自己读主题。
library;

import 'package:flutter/foundation.dart' show immutable, listEquals;
import 'package:flutter/painting.dart' show TextStyle;

/// 字族 + 回退链；都为空 = 引擎默认字体。
@immutable
class LyricVisualizerFont {
  const LyricVisualizerFont({this.family, this.fallback});

  LyricVisualizerFont.ofStyle(TextStyle style)
    : family = style.fontFamily,
      fallback = style.fontFamilyFallback;

  /// 一条字体链（`[0]` 是主字体）；空链 = null。
  static LyricVisualizerFont? ofChain(List<String> chain) => chain.isEmpty
      ? null
      : LyricVisualizerFont(
          family: chain.first,
          fallback: chain.length < 2 ? null : chain.sublist(1),
        );

  static const LyricVisualizerFont none = LyricVisualizerFont();

  final String? family;
  final List<String>? fallback;

  /// 换主字族（主题指定的）：原来的字体接在它后面，本机没有或缺字时落回去。
  LyricVisualizerFont withFamily(String? next) => next == null
      ? this
      : LyricVisualizerFont(
          family: next,
          fallback: family == null ? fallback : <String>[family!, ...?fallback],
        );

  TextStyle get style =>
      TextStyle(fontFamily: family, fontFamilyFallback: fallback);

  /// 排版缓存键的一部分。
  String get key => <String>[family ?? '', ...?fallback].join(',');

  @override
  bool operator ==(Object other) =>
      other is LyricVisualizerFont &&
      other.family == family &&
      listEquals(other.fallback, fallback);

  @override
  int get hashCode =>
      Object.hash(family, fallback == null ? null : Object.hashAll(fallback!));
}
