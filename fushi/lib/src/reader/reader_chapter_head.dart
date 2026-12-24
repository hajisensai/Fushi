import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_layout_geometry.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

/// 章节 HTML `<head>` 最前面那一段（排在书自己的一切 `<meta>` / CSS 之前，书内 CSP 因此
/// 管不到它）。
///
/// 分两半：
///  * [cachedStart] 不随窗口变，净化时写进字节、跟着章节 LRU 一起缓存：FOUC 遮罩、图片上限
///    那条规则的宿主、几何写入口的源码，末尾留一个占位注释。
///  * [liveScripts] 每次下发时换掉占位注释（[splice]）：引擎脚本的引用与这一刻的几何。几何
///    不进缓存——预取好的章、翻回来的章在窗口变过之后仍按新几何首次排版。
abstract final class ReaderChapterHead {
  /// 遮罩：正文透明，并盖一层透明的挡点击层。
  ///
  /// 不用 `visibility:hidden`：它可继承，摘掉时整章每个元素重算样式（4.8 万字约 24 ms）；
  /// `opacity` 只作用于 body 自己。挡点击那层补上 `visibility:hidden` 原有的「看不见就点
  /// 不到」。
  static const String cloak =
      '<style id="fushi-cloak">body{opacity:0!important}'
      "html::after{content:'';position:fixed;inset:0;z-index:2147483647}"
      '</style>';

  /// 揭开正文。遮罩平时由引擎装好后自己摘；引擎没装上的每条失败路径都由宿主发这一句，
  /// 用户至少看得到没分页的正文。
  static const String revealScript =
      "(function(){var c=document.getElementById('fushi-cloak');"
      'if(c)c.remove();})();';

  static const String _marker = '<!--fushi-reader-live-head-->';

  static String get cachedStart =>
      '$cloak<style id="__fushi-image-box"></style>'
      '<script>${ReaderEngineAssets.script(ReaderEngineAssets.manifest.head)}'
      '</script>$_marker';

  /// 引擎脚本 `defer`：与解析并行取，解析完、`load` 之前执行，不挡正文解析。
  ///
  /// [spread] / [columnGapPx] 与正文 CSS 用的是同一对值：一屏两栏时右边距要并进列宽的余数
  /// （geometry.js 的 `pages`），正文还没解析、读不到计算样式，所以由这里给。
  static String liveScripts({
    required ReaderViewMode mode,
    required bool verticalWriting,
    required ReaderLayoutGeometry geometry,
    required ReaderSpreadLayout spread,
    required int columnGapPx,
    required String engineUrl,
  }) {
    final String hint = jsonEncode(<String, Object?>{
      'viewMode': mode.storedName,
      'verticalWriting': verticalWriting,
      ...geometry.toJson(),
      'pagesPerScreen': spread.isDouble ? 2 : 1,
      'pageGapPx': columnGapPx,
      for (final String name in const <String>[
        'bottomOverlapPx',
        'trailingSpacerHeightCss',
        'trailingSpacerWidthCss',
      ])
        name: ReaderEngineConstants.values[name],
    });
    return '<script defer src="${htmlEscape.convert(engineUrl)}" '
        '${ReaderEngineScript.tagAttribute}></script>'
        '<script>window.__fushiReaderGeometry.applyHint($hint);</script>';
  }

  /// 把 [html] 里的占位注释换成 [scripts]（没有占位注释时原样返回）。占位在 `<head>` 最前，
  /// 查找只扫开头那一小段。
  static Uint8List splice(Uint8List html, String scripts) {
    final int at = _indexOf(html, _markerBytes);
    if (at < 0) return html;
    final Uint8List insert = utf8.encode(scripts);
    final int tail = at + _markerBytes.length;
    return Uint8List(html.length - _markerBytes.length + insert.length)
      ..setRange(0, at, html)
      ..setRange(at, at + insert.length, insert)
      ..setRange(
        at + insert.length,
        html.length - _markerBytes.length + insert.length,
        html,
        tail,
      );
  }

  static final Uint8List _markerBytes = ascii.encode(_marker);

  static int _indexOf(Uint8List bytes, Uint8List pattern) {
    final int last = bytes.length - pattern.length;
    for (int at = 0; at <= last; at++) {
      int matched = 0;
      while (matched < pattern.length &&
          bytes[at + matched] == pattern[matched]) {
        matched++;
      }
      if (matched == pattern.length) return at;
    }
    return -1;
  }
}
