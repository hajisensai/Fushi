import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:fushi/src/models/cjk_font_families.dart';
import 'package:fushi/src/reader/reader_settings.dart';

/// 中文竖排时把弯引号 “ ” 画成直角引号的随包字体。
///
/// 简转繁的电子书常留着简体横排的 “ ”。它们在竖排里没有约定的样子，画成什么全看正文
/// 字体与引擎版本（侧躺、直立、甚至看着左右颠倒）。中文竖排的惯例是直角引号：繁体
/// 「」，简体『』（GB/T 15834 竖排条款）。
///
/// 只换字形、不改正文：字体的 cmap 把 U+201C / U+201D 指到直角引号，所以查词、选区、
/// 字符位置、复制与制卡拿到的仍是原书的字符。每个引号带两个字形，引擎把它整体转 90°
/// 或直立走 `vert` 都画出同一个样子（见 `fushi/tool/fonts/gen_vertical_quotes.py`）。
///
/// 单引号 ‘ ’ 刻意不换：’ 与英文撇号（don’t）是同一个码位，字体看不到上下文，换了会
/// 把撇号画成引号。
enum ReaderVerticalQuoteFont {
  /// “ ” → 「 」。
  corner('Fushi Vertical Quotes Corner', 'FushiVerticalQuotesCorner.woff2'),

  /// “ ” → 『 』。
  white('Fushi Vertical Quotes White', 'FushiVerticalQuotesWhite.woff2');

  const ReaderVerticalQuoteFont(this.family, this._fileName);

  /// CSS 字族名。
  final String family;
  final String _fileName;

  /// 随包资产 key（`pubspec.yaml` 整体登记了 `assets/fonts/`）。
  String get assetKey => 'assets/fonts/$_fileName';

  /// 阅读器请求拦截器识别的路径。
  String get urlPath => '/fushi-assets/$_fileName';

  /// 拦截器用：[path] 是不是这里的字体，不是返回 null。
  static ReaderVerticalQuoteFont? forUrlPath(String path) {
    for (final ReaderVerticalQuoteFont font in values) {
      if (font.urlPath == path) return font;
    }
    return null;
  }

  /// 本平台能不能用。Linux 的阅读器对竖排文字强制打开 `vert`（见
  /// `VerticalGlyphFeatures`），被引擎旋转的引号会再换一次竖排字形、转两遍，所以那里
  /// 不注入，设置项也不显示。
  static bool supported({TargetPlatform? platform}) =>
      (platform ?? defaultTargetPlatform) != TargetPlatform.linux;

  /// 这段内容用哪款；null = 不注入。正文与歌词共用的唯一判据：开关打开、竖排、内容语言
  /// 明确是中文。日文与语言未知的书不动。
  ///
  /// 『』只给写明简体的书（`zh-Hans` / `zh-CN`…）。只标 `zh` 的书用「」：需要这个功能的
  /// 简转繁电子书大多只标 `zh`，当成简体就画错了。
  static ReaderVerticalQuoteFont? resolve({
    required bool enabled,
    required bool vertical,
    String? contentLanguage,
    TargetPlatform? platform,
  }) {
    if (!enabled || !vertical || !supported(platform: platform)) return null;
    return switch (cjkScriptForLanguageTag(contentLanguage)) {
      CjkScript.traditionalChinese || CjkScript.simplifiedChinese =>
        declaredChineseScriptForLanguageTag(contentLanguage) ==
                CjkScript.simplifiedChinese
            ? white
            : corner,
      CjkScript.japanese || CjkScript.korean || null => null,
    };
  }

  /// 注入的 `@font-face`；`unicode-range` 只有 “ ”，其余字符照旧落到原来的链。
  String get fontFace =>
      '@font-face { font-family: "$family"; '
      'src: url("${ReaderCustomFontCss.resourceUrl(urlPath)}") format("woff2"); '
      'unicode-range: U+201C-201D; font-display: block; }';

  /// 把本字体放到 [chain]（一条 CSS `font-family` 值）最前面。
  String prependTo(String chain) =>
      chain.isEmpty ? '"$family"' : '"$family", $chain';
}
