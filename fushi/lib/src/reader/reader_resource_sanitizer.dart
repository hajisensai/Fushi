import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:fushi/src/reader/vertical_glyph_features.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/epub/epub_book.dart' show EpubChapter;
import 'package:fushi_engine/models/content_language.dart' show htmlLanguageTag;

/// 阅读器下发章节 HTML / 书内 CSS 前的清洗链。
///
/// 实现只有一份，在 `native/fushi_compute/src/parse/sanitize.rs`（经
/// [ReaderSanitizeNative] 调用），输出与原 Dart 正则实现逐字节一致；这里只是门面。生产路径
/// （`webview.part.dart`）走后台入口 [buildChapterFileOffUi] / [sanitizeCssFileOffUi]：
/// 读盘与整条链（一次 FFI，长章十几毫秒）都在后台 isolate，成品经 isolate 退出移交。下面的 String 入口是同一份原生实现的单步视图，供测试与零散调用（String 先编成
/// UTF-8 再过界，孤立代理会变成 U+FFFD——生产路径的输入是磁盘字节，不受影响）。
///
/// 各步语义（规则记在这里，正则 / 回溯等价性写在 Rust 侧）：
///
/// - **XHTML 自闭合**（[sanitizeXhtml]）：XHTML 当 text/html 下发时，HTML5 分词器忽略非 void
///   元素的自闭合斜杠，`<tag …/>` 变成未闭合的开标签。BUG-079：`<script/>` / `<style/>` /
///   `<title/>` 等 raw-text 元素吞掉后续全部内容、整页空白；BUG-737：`<a id="toc-N"/>` 经
///   adoption agency 把后面整章正文包进 `<a>`，点按查词在 `closest('a')` 处放弃。所以把每个
///   自闭合非 void 元素改写成显式成对标签（在 XHTML 里是同一个空元素），void 元素
///   （`<br/>`、`<img/>`…）保留自闭合。属性里的引号串整段当一个 token，属性值内的字面 `/>`
///   （`<a href="a/>b"/>`）不会被当成标签结尾。
/// - **插图不懒加载**（[stripImageLoadingAttributes]，BUG-3533）：去掉正文 `<img>` 的
///   `loading` 属性（连原书自带的 `loading="lazy"` 一起），所有插图按浏览器默认（eager）
///   加载。分页 / 连续 / VN 的章节几何（maxScroll、章首章末落点、跨章判定、VN 屏切分）都要靠
///   每张图的真实尺寸：懒图在离视口远的分页列 / 脱离文档的 VN 源树里永不加载、保持 0 尺寸，
///   章节被算短，插图还没看完就被判到章末跨章。跨章首开的读图开销由下一章插图预热承担。
/// - **合并前导插图**（[injectImagesAfterBodyOpen]，TODO-1174）：插到 `<body…>` 之后（独立
///   插图属于它引出的那章的开头）；没有 `<body>` 时插到正文开头（头部元素之后）。
/// - **head 注入**（[injectReaderHead]）：`headStart` 紧跟 `<head>`（FOUC 遮罩必须先于书内 CSS
///   生效），`headEnd` 紧贴 `</head>` 之前（阅读器样式在 `!important` 平局中胜出，阅读器
///   viewport meta 排在书自带的之后——WebKit 取最后一个）。没有 `</head>` 时两段都放 `<head>`
///   后；没有 `<head>` 时两段都放在 `<html…>` 之后——绝不早于它：`headStart` 里的脚本往根
///   元素写内联样式，先于 `<html style>` 执行的话，书的根样式与脚本写的几何只留得下一份。
///   标签按 HTML 分词器认（注释、属性值、原始文本里的字样不算）。
/// - **标准模式**（只在整章入口 [buildChapterHtml] / [chapterTextMap]，BUG-6189）：输出最前面
///   恒为 `<!DOCTYPE html>`。XHTML 按 XML 解析时没有怪异模式，当 text/html 下发后却由第一个
///   DOCTYPE 定文档模式——缺声明落 quirks（表格不继承字号、行盒 strut 与百分比高度规则都
///   不同），HTML 4.01 / XHTML 1.0 Transitional 落 quirks / limited-quirks。所以不看章节自带
///   什么声明、无条件前置：作者的声明排在它后面，按 HTML 标准被忽略。阅读器的章节文档因此
///   只有标准模式这一种，布局 / 几何代码不需要再按文档模式分情况。
/// - **CSS**（[sanitizeCss]）：行首的 `-epub-*` 前缀属性改写成标准 / `-webkit-` 写法，
///   `-epub-writing-mode` 删掉（书写方向由阅读器统一控制）。
abstract final class ReaderResourceSanitizer {
  static ReaderSanitizeNative get _native => ReaderSanitizeNative.instance;

  /// 章节 HTML 整条链：[raw] 是磁盘上的原始字节（非 UTF-8 字节按 U+FFFD 容忍，
  /// HBK-AUDIT-118），返回下发给 WebView 的最终 UTF-8 字节，以及同一次调用里从这份输出
  /// 建的 [ChapterTextMap]（章节坐标映射表，与 WebView 拿到的 DOM 同源）。顺序固定为 XHTML
  /// 自闭合 → 去掉插图 `loading` 属性 → 内容语言 → 合并前导插图 [mergedImagesHtml] → head
  /// 注入，输出最前面是标准模式 doctype。
  ///
  /// 内容语言：章节当 text/html 下发，HTML 解析器不认 `xml:lang`；所以书里只写了
  /// `xml:lang` 的元素补上同值的 `lang`，根元素没声明语言时标上 [contentLanguage]（本书的
  /// 内容语言，经 [htmlLanguageTag] 归一；null = 不标）。没有生效的语言时，字体链兜不住的字形
  /// 由系统区域的 CJK 回退字体画——中文系统上日文书出中文字形，反之亦然。
  static SanitizedChapterHtml buildChapterHtml(
    Uint8List raw, {
    required String mergedImagesHtml,
    required String headStart,
    required String headEnd,
    required String? contentLanguage,
  }) {
    final ({Uint8List html, ChapterTextMap? textMap}) out = _native
        .chapterDocument(
          raw,
          steps:
              ReaderSanitizeNative.stepXhtml |
              ReaderSanitizeNative.stepStripImageLoading |
              ReaderSanitizeNative.stepContentLanguage |
              ReaderSanitizeNative.stepBodyImages |
              ReaderSanitizeNative.stepReaderHead,
          images: _utf8(mergedImagesHtml),
          headStart: _utf8(headStart),
          headEnd: _utf8(headEnd),
          lang: _utf8(htmlLanguageTag(contentLanguage) ?? ''),
        );
    return SanitizedChapterHtml(out.html, out.textMap);
  }

  /// [buildChapterHtml] 的后台 isolate 版：自己读 [filePath]。[pendingMarker] 给了就顺带
  /// 回报原文里有没有它（在线书占位页的标记，见 [BuiltChapterHtml.pending]）。
  static Future<BuiltChapterHtml> buildChapterFileOffUi(
    String filePath, {
    required String mergedImagesHtml,
    required String headStart,
    required String headEnd,
    required String? contentLanguage,
    String? pendingMarker,
  }) => runIsolateWithRoots(() {
    final Uint8List raw = File(filePath).readAsBytesSync();
    return BuiltChapterHtml(
      buildChapterHtml(
        raw,
        mergedImagesHtml: mergedImagesHtml,
        headStart: headStart,
        headEnd: headEnd,
        contentLanguage: contentLanguage,
      ),
      pending:
          pendingMarker != null &&
          utf8.decode(raw, allowMalformed: true).contains(pendingMarker),
    );
  }, debugName: 'reader-chapter-html');

  /// 一章的 [ChapterTextMap]，章节还没下发过（有声书跨章换算、TTS 朗读计划、后台重定位）
  /// 时用：走 [buildChapterHtml] 同一条链里会改变建出来的树的那两步（XHTML 自闭合展开、
  /// 标准模式 doctype）。其余几步不产生文本节点——去 `loading` 属性只改属性、合并插图只插 `<img>`、head 注入
  /// 只往 `<head>` 里加样式与 meta——所以映射表与下发出去的那份逐项相同（Rust 侧
  /// `text_map_comes_from_the_served_html` 钉住）。[chapterHtml] 是已解码的章节文本。
  /// 输出解析不了时返回 null（`package:html` 会抛异常的输入）。实现只有一份
  /// （[ReaderSanitizeNative.chapterTextMapOfText]，引擎的字幕书锚点迁移同用它）。
  static ChapterTextMap? chapterTextMap(String chapterHtml) =>
      _native.chapterTextMapOfText(chapterHtml);

  /// [chapterTextMap] 的后台 isolate 版：章节正文也在那边读。
  static Future<ChapterTextMap?> chapterTextMapOffUi(EpubChapter chapter) =>
      runIsolateWithRoots(
        () => chapterTextMap(chapter.transientHtml),
        debugName: 'reader-chapter-text-map',
      );

  /// 书内 CSS 整条链：原始字节进、最终 UTF-8 字节出（非 UTF-8 字节容忍，HBK-AUDIT-118）。
  static Uint8List sanitizeCssBytes(Uint8List raw) => _native.css(raw);

  /// [sanitizeCssBytes] 的后台 isolate 版：自己读 [filePath]。
  ///
  /// Linux 上多一步：书自己转回横排的块补竖排字形特性的复位
  /// （[VerticalGlyphFeatures.resetInHorizontalBlocks]），也在后台做；其它平台原样返回。
  /// 平台在进 isolate 前取好传过去。
  static Future<Uint8List> sanitizeCssFileOffUi(String filePath) {
    final TargetPlatform platform = defaultTargetPlatform;
    return runIsolateWithRoots(
      () => VerticalGlyphFeatures.resetInHorizontalBlocksBytes(
        sanitizeCssBytes(File(filePath).readAsBytesSync()),
        platform: platform,
      ),
      debugName: 'reader-css',
    );
  }

  /// 单步：自闭合非 void 元素展开成成对标签。
  static String sanitizeXhtml(String html) =>
      _step(html, ReaderSanitizeNative.stepXhtml);

  /// 单步：去掉 `<img>` 的 `loading` 属性（引号内的字样不动，标签名大小写原样保留）。
  static String stripImageLoadingAttributes(String html) =>
      _step(html, ReaderSanitizeNative.stepStripImageLoading);

  /// 单步：[imagesHtml] 插到 `<body…>` 之后（前后各加一个换行）；为空时原样返回。
  static String injectImagesAfterBodyOpen(String html, String imagesHtml) {
    if (imagesHtml.isEmpty) return html;
    return _step(html, ReaderSanitizeNative.stepBodyImages, images: imagesHtml);
  }

  /// 单步：阅读器 head 注入。
  static String injectReaderHead(
    String html, {
    required String headStart,
    required String headEnd,
  }) => _step(
    html,
    ReaderSanitizeNative.stepReaderHead,
    headStart: headStart,
    headEnd: headEnd,
  );

  /// 单步：书内 CSS 改写。
  static String sanitizeCss(String css) => utf8.decode(
    _native.css(_utf8(css), flags: ReaderSanitizeNative.inputIsText),
  );

  static String _step(
    String html,
    int steps, {
    String images = '',
    String headStart = '',
    String headEnd = '',
  }) {
    return utf8.decode(
      _native.chapterHtml(
        _utf8(html),
        steps: steps | ReaderSanitizeNative.inputIsText,
        images: _utf8(images),
        headStart: _utf8(headStart),
        headEnd: _utf8(headEnd),
      ),
    );
  }

  static Uint8List _utf8(String s) => s.isEmpty ? Uint8List(0) : utf8.encode(s);
}

/// 下发给 WebView 的一章：最终 HTML 字节，以及同一次清洗从这份 HTML 建的坐标映射表
/// （解析不了时为 null）。阅读器按章 LRU 缓存的就是它，映射表跟着 HTML 一起换。
final class SanitizedChapterHtml {
  const SanitizedChapterHtml(this.bytes, this.textMap);

  final Uint8List bytes;
  final ChapterTextMap? textMap;
}

/// [ReaderResourceSanitizer.buildChapterFileOffUi] 的产物。
final class BuiltChapterHtml {
  const BuiltChapterHtml(this.chapter, {required this.pending});

  final SanitizedChapterHtml chapter;

  /// 这一份是在线书还没取到正文的占位页：预取到它不进缓存，也不拿去应付之后的请求。
  final bool pending;
}
