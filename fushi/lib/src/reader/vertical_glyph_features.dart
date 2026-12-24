import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;

/// 竖排容器要写的 `font-feature-settings`——所有竖排 WebView 画面的唯一出处
/// （正文三种布局、歌词、片段导出、词典翻阅整条阅读）。
///
/// Linux 的 WPE WebKit（Skia 后端）在竖排里不替字体打开 OpenType `vert`：
/// `ComplexTextControllerSkia.cpp` 只带 CSS 显式要求的特性，被 Skia 取代的旧 HarfBuzz
/// 后端里「竖排就加 vert / vrt2」那一段没有搬过来（wpewebkit 2.52.5 与上游 main 都是）。
/// 于是字体明明带竖排字形，也画横排的：、。 落在字格左下，「」（）是横排形，ー — 是横线，
/// → 不转向。随包标点子集（[ReaderVerticalPunctuationFont]）靠的正是 `vert`，同样失效。
/// Blink（Windows / Android）自己会开，其余平台一律不输出、与改动前逐字节相同。
///
/// 上游限制下的兼容层。影响范围：只有 Linux。清理条件：随包与便携包所用的 WPE WebKit 在
/// 竖排里自己开 `vert` 之后，删掉 [_engineNeedsExplicitVert] 的 Linux 分支即可。
abstract final class VerticalGlyphFeatures {
  static bool _engineNeedsExplicitVert(TargetPlatform platform) =>
      platform == TargetPlatform.linux;

  /// 「竖排比例字距」（`vpal`）在这个平台上会不会下发。不会的平台要把设置项藏起来，
  /// 免得留一个拨了没反应的开关。
  static bool supportsProportional({TargetPlatform? platform}) =>
      !_engineNeedsExplicitVert(platform ?? defaultTargetPlatform);

  /// 竖排容器的 `font-feature-settings` 值；空串 = 什么都不用写。
  ///
  /// [proportional] 是阅读器的「竖排比例字距」（`vpal`）。Linux 上不与 `vert` 一起发：
  /// 该引擎按横排方向整形，把 `vpal` 的竖向位移画成横向偏移，破折号断成两截、括号错开
  /// （WebKitGTK 2.54.5 实测）；单独发 `vpal` 在那里本来就没有正确效果。
  static String value({bool proportional = false, TargetPlatform? platform}) {
    if (_engineNeedsExplicitVert(platform ?? defaultTargetPlatform)) {
      return "'vert' 1";
    }
    return proportional ? "'vpal' 1" : '';
  }

  /// [value] 的整条声明（含分号）；没有要写的时为空串。
  static String declaration({
    bool proportional = false,
    bool important = false,
    TargetPlatform? platform,
  }) {
    final String v = value(proportional: proportional, platform: platform);
    if (v.isEmpty) return '';
    return 'font-feature-settings: $v${important ? ' !important' : ''};';
  }

  /// 末尾的否定先行断言跳过括号里的条件：`@supports (writing-mode: horizontal-tb)` 里插进
  /// 分号，整个条件就作废、那一块样式全不生效。
  static final RegExp _horizontalWritingMode = RegExp(
    r'(?<![\w-])(?:-webkit-)?writing-mode\s*:\s*horizontal-tb'
    r'(?:\s*!\s*important)?(?!\s*(?:!\s*important\s*)?\))',
    caseSensitive: false,
  );

  /// 书内样式表：竖排正文里由书自己转回横排的块（横排的表、图注）会继承到 `vert`，
  /// 把横排的「ー」画成竖排形。给每条横排声明补一条复位。复位不带 `!important`，
  /// 盖不过阅读器写在 `body` 上的那条——正文仍是竖排字形。
  static String resetInHorizontalBlocks(
    String css, {
    TargetPlatform? platform,
  }) {
    if (!_engineNeedsExplicitVert(platform ?? defaultTargetPlatform)) {
      return css;
    }
    return css.replaceAllMapped(
      _horizontalWritingMode,
      (Match m) => '${m[0]};font-feature-settings:normal',
    );
  }

  /// [resetInHorizontalBlocks] 的字节入口（[css] 已是合法 UTF-8）。不需要改写时原样返回。
  static Uint8List resetInHorizontalBlocksBytes(
    Uint8List css, {
    TargetPlatform? platform,
  }) {
    if (!_engineNeedsExplicitVert(platform ?? defaultTargetPlatform)) {
      return css;
    }
    return utf8.encode(
      resetInHorizontalBlocks(utf8.decode(css), platform: platform),
    );
  }
}
