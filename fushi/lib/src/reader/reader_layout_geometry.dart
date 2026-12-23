import 'package:flutter/foundation.dart' show immutable;

/// 决定正文首次排版的那组几何：视口、四边的栏与安全区让位、四边距百分比。
///
/// 章节 HTML 的 `<head>`（[ReaderChapterHead]）与引擎 config（`ReaderEngineConfig`）都从
/// 这一个值下发、键名相同：两边的数一致，引擎装上时才不会改动任何一个变量、不用把整章
/// 再排一次。
@immutable
class ReaderLayoutGeometry {
  const ReaderLayoutGeometry({
    required this.chromeTopInset,
    required this.chromeBottomInset,
    this.chromeLeftInset = 0,
    this.chromeRightInset = 0,
    required this.pageWidth,
    required this.pageHeight,
    required this.marginTop,
    required this.marginBottom,
    required this.marginLeft,
    required this.marginRight,
  });

  final double chromeTopInset;
  final double chromeBottomInset;
  final double chromeLeftInset;
  final double chromeRightInset;
  final double? pageWidth;
  final double? pageHeight;
  final double marginTop;
  final double marginBottom;
  final double marginLeft;
  final double marginRight;

  Map<String, Object?> toJson() => <String, Object?>{
    'chromeTopInset': chromeTopInset,
    'chromeBottomInset': chromeBottomInset,
    'chromeLeftInset': chromeLeftInset,
    'chromeRightInset': chromeRightInset,
    'dartPageWidth': pageWidth?.round(),
    'dartPageHeight': pageHeight?.round(),
    'marginTop': marginTop,
    'marginBottom': marginBottom,
    'marginLeft': marginLeft,
    'marginRight': marginRight,
  };
}
