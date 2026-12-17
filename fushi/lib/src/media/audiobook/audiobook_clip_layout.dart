import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart' show immutable;
import 'package:fushi/src/media/audiobook/audiobook_clip_export.dart'
    show AudiobookClipEmphasisRange;
import 'package:fushi_engine/epub/epub_book.dart' show EpubRubyAnnotation;

/// 有声书片段视频的画面规格（纯数据 + 纯函数，与设计系统无关：这里只定画布尺寸、
/// 字号、主题色与注音显示方式，画面本身由 `audiobook_clip_webview_render.dart` 用
/// 一份 HTML 排版——横排 / 竖排同一条渲染路径，振假名照阅读器的 `<ruby>` 画）。
///
/// 此前横排走 Flutter 离屏 RepaintBoundary 栅格化、竖排走 WebView，两套渲染各自
/// 维护高亮 / 强调 / 插图语义；Flutter 文本排不了 ruby，导出画面因此丢了振假名。
/// 收成一条 HTML 路径后，「阅读器能显示的，导出画面也能显示」只需维护一处。

/// 片段画面里振假名的显示方式，跟随阅读器的 `furiganaMode`
/// （[audiobookClipFuriganaFor]）。
enum AudiobookClipFurigana {
  /// 正常显示。
  shown,

  /// 显示但淡化（阅读器 `dimmed`）。
  dimmed,

  /// 不显示（阅读器 `hidden`）。
  hidden,
}

/// 阅读器 `ReaderSettings.furiganaMode`（`off` / `toggle` / `hidden` / `dimmed`）→
/// 片段画面的振假名显示方式。
///
/// `toggle` 在阅读器里是「默认遮住、点按揭示」——视频没法点按，遮住就等于永远看不到，
/// 所以导出按显示处理；只有用户明确选了 `hidden` 才不画。未知值按显示。
AudiobookClipFurigana audiobookClipFuriganaFor(String readerMode) =>
    switch (readerMode.toLowerCase().trim()) {
      'hidden' || 'hide' => AudiobookClipFurigana.hidden,
      'dimmed' => AudiobookClipFurigana.dimmed,
      _ => AudiobookClipFurigana.shown,
    };

/// 片段分享文本图的布局规格（纯数据）。输出分辨率按写排方向取默认手机屏尺寸——
/// 竖排=竖屏 1080×1920、横排=横屏 1920×1080（TODO-1147 用户回访「分辨率不对」；
/// 此前横排也塞竖屏 1080×1920 画布），沿用阅读主题色（D2）。
@immutable
class AudiobookClipTextLayout {
  const AudiobookClipTextLayout({
    required this.width,
    required this.height,
    required this.padding,
    required this.fontSize,
    required this.lineHeight,
    required this.vertical,
    required this.background,
    required this.foreground,
    required this.highlight,
    this.furigana = AudiobookClipFurigana.shown,
    this.contentLanguage,
  });

  /// 输出图宽（px）。
  final int width;

  /// 输出图高（px）。
  final int height;

  /// 文本块四周留白（px，逻辑像素）。
  final double padding;

  /// 文本字号（逻辑像素）。已按文本长度自适应缩小，保证长选区不溢出。
  final double fontSize;

  /// 行高倍数。
  final double lineHeight;

  /// 是否竖排（vertical-rl / vertical-lr）。
  final bool vertical;

  /// 背景色（阅读主题 bg）。
  final Color background;

  /// 文字色（阅读主题 fg）。
  final Color foreground;

  /// 逐句高亮跟随色（阅读主题 sasayaki——有声书当前句跟读高亮的背景衬色）。
  /// 与阅读器正文里 `::highlight(fushi-sasayaki)` 同一真相源（`ReaderThemeColors.sasayaki`），
  /// 导出卡片把它当整句背景衬底涂在 fg 文字之下，复刻「逐句高亮跟随」观感（TODO-1013）。
  final Color highlight;

  /// 振假名显示方式（跟随阅读器 `furiganaMode`）。
  final AudiobookClipFurigana furigana;

  /// 本书的内容语言（BCP 47；null = 未知）。画面文档的 `lang` 跟它走，字形回退与阅读器
  /// 正文一致（中文系统上日文书不出中文字形）。
  final String? contentLanguage;
}

/// 纯函数：按选中文本长度 + 阅读设置算出文本图布局。
///
/// - [textLength]：选中文本字符数，用于自适应缩小字号（长选区不溢出/不被截断）。
/// - [baseFontSize]：阅读器正文字号（`ReaderSettings.fontSize`，逻辑 px）。
/// - [vertical] / [lineHeight] / [background] / [foreground]：沿用阅读主题（D2）。
/// - [highlight]：逐句高亮跟随色（`ReaderThemeColors.sasayaki`，TODO-1013），作为整句
///   背景衬底涂在文字之下，复刻有声书当前句跟读高亮。
/// - [width] / [height]：输出分辨率。不传（null）时按 [vertical] 取默认手机屏尺寸：
///   竖排=竖屏 1080×1920、横排=横屏 1920×1080（TODO-1147 用户回访）。渲染画布 /
///   JPG 帧 / ffmpeg scale+pad 全链共用 layout.width/height 单一真相源，无二次缩放。
///
/// 字号规则（TODO-1282 用户回访「字体太小·应按 EPUB 生成不是 SRT」）：分享卡片要像
/// EPUB 书页那样大字铺满，而非 SRT 字幕小条。核心是「按可用画布面积自适应铺满」——
/// CJK 近方块，每字占 fontSize × (fontSize × lineHeight)，可用面积（去 padding）里塞
/// [textLength] 字、留 fillFactor 呼吸余量，解出字号 sqrt(area×fillFactor/(len×lineHeight))；
/// 下限跟随 [baseFontSize]（EPUB 正文字号，reader 字号越大导出越大 → 真按 EPUB 走），
/// 夹在 [minFontSize, maxFontSize]。HTML 画面的 `__clipFit` 兜底溢出（只缩不放，横竖排
/// 同一套；振假名占的行间距也算在内），故此处放心给大字，实际渲染再收敛到「铺满且不溢出」。
/// padding 取较小边的 8%，给文本留呼吸空间。
AudiobookClipTextLayout computeClipTextLayout({
  required int textLength,
  required double baseFontSize,
  required bool vertical,
  required double lineHeight,
  required Color background,
  required Color foreground,
  required Color highlight,
  AudiobookClipFurigana furigana = AudiobookClipFurigana.shown,
  String? contentLanguage,
  int? width,
  int? height,
  double minFontSize = 32,
  double maxFontSize = 144,
}) {
  // TODO-1147（用户回访「分辨率不对」）：默认输出尺寸跟写排方向走——竖排文字用
  // 竖屏 1080×1920，横排文字用横屏 1920×1080（默认手机竖/横屏标准尺寸）。
  final int outWidth = width ?? (vertical ? 1080 : 1920);
  final int outHeight = height ?? (vertical ? 1920 : 1080);
  // 面积自适应字号（TODO-1282）：消除旧「12 字反比缩、18px 地板」的特殊情况——那让
  // 一句普通日文正文在 1080/1920 画布上收到 ~18px 的字幕大小。改为按可用画布面积铺满。
  final double base = baseFontSize <= 0 ? 22 : baseFontSize;
  final double effectiveLineHeight = lineHeight <= 0 ? 1.6 : lineHeight;
  final int safeLen = textLength <= 0 ? 1 : textLength;
  final double shorterEdge = (outWidth < outHeight ? outWidth : outHeight)
      .toDouble();
  final double padding = (shorterEdge * 0.08).clamp(24.0, 96.0);
  final double usableW = (outWidth - padding * 2).clamp(
    1.0,
    outWidth.toDouble(),
  );
  final double usableH = (outHeight - padding * 2).clamp(
    1.0,
    outHeight.toDouble(),
  );
  // fillFactor 0.55：留换行不满行 + 高亮衬底内边距的余量，避免一上来就被 fit 大幅回缩。
  const double fillFactor = 0.55;
  final double areaFit = math.sqrt(
    usableW * usableH * fillFactor / (safeLen * effectiveLineHeight),
  );
  // 下限跟随 EPUB 正文字号（base×1.6），夹进 [minFontSize, maxFontSize]；再把面积解出的
  // 字号夹进 [floor, maxFontSize]。短句 → 顶到 maxFontSize 大字；长句 → 逐级收但不塌成字幕。
  final double floor = (base * 1.6).clamp(minFontSize, maxFontSize);
  final double fontSize = areaFit.clamp(floor, maxFontSize);
  return AudiobookClipTextLayout(
    width: outWidth,
    height: outHeight,
    padding: padding,
    fontSize: fontSize,
    lineHeight: effectiveLineHeight,
    vertical: vertical,
    background: background,
    foreground: foreground,
    highlight: highlight,
    furigana: furigana,
    contentLanguage: contentLanguage,
  );
}

/// 多句整段文本的一段（一句 / 一个 cue 对应的文本 + 该句后夹带的 EPUB 插图）。
@immutable
class AudiobookClipTextSegment {
  const AudiobookClipTextSegment({
    required this.text,
    this.rubies = const <EpubRubyAnnotation>[],
    this.images = const <Uint8List>[],
    this.emphasis,
  });

  /// 该句画面文本（EPUB 正文；解不出正文时为 cue 文本）。
  final String text;

  /// [text] 里的振假名（区间相对 [text]、互不重叠、按序）。
  final List<EpubRubyAnnotation> rubies;

  /// TODO-1127：该句文本之后、下一句之前在 DOM 文档序里夹带的 EPUB 插图字节
  /// （PNG/JPEG，已从 WebView 选区抽取并按需降采样）。空列表 = 该句无夹图。一句后
  /// 可能连着多张插图，列表按文档序保留插入顺序。
  final List<Uint8List> images;

  /// 拍板 GQoBc2cIjq：用户选区落在本句里的范围（null = 本句不强调）。卡片显示的是
  /// 覆盖整段音频的完整句子，选区只是其中一部分时由 `audiobookClipSelectionEmphasis`
  /// 算出，渲染层画下划线强调。
  final AudiobookClipEmphasisRange? emphasis;
}

/// TODO-1167 流式渲染回调：渲染层每产出一帧就调一次。[highlightIndex] 是这一帧高亮的
/// 句下标（-1=无句高亮），[pngBytes] 是该帧 PNG（null=渲染失败）。调用方即时消费（后台
/// isolate 编码 + 落盘）后返回 true 继续渲下一帧、false 提前停止（如遇编码失败或只需单帧）。
///
/// 用回调而非返回 `List<Uint8List?>`：让每次内存里只驻留一帧 PNG，渲一帧→编码落盘→释放，
/// 避免把 N 帧 1080×1920 PNG 同时驻留导致 native OOM。
typedef AudiobookClipFrameSink =
    Future<bool> Function(int highlightIndex, Uint8List? pngBytes);
