import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:test/test.dart';

/// BUG-6189：XHTML 章节当 text/html 下发，文档模式由第一个 DOCTYPE 决定。整章入口
/// （下发给 WebView 的 [ReaderResourceSanitizer.buildChapterHtml] 与离线建映射表的
/// [ReaderResourceSanitizer.chapterTextMap]）必须恒为标准模式，且两边映射表同源；单步
/// 片段入口不加 doctype。Rust 侧 `chapter_document_is_always_standards_mode` 用解析器的
/// 文档模式判定钉住「前置后一定是 no-quirks」，这里钉住 Dart 入口确实走了那条路。
void main() {
  const String doctype = '<!DOCTYPE html>';
  // `<p>` 里直接跟 `<table>`：quirks 下表格留在段落里、表格文字不继承字号（反馈的现象）。
  const String body =
      '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>c</title></head>'
      '<body><p>吾輩は<ruby>猫<rt>ねこ</rt></ruby>である。<table><tr><td>名前は'
      'まだ無い。</td></tr></table>ab cd</p><a id="toc-1"/><p>どこで</p>'
      '</body></html>';
  const Map<String, String> preambles = <String, String>{
    '只有 XML 声明': '<?xml version="1.0" encoding="utf-8"?>\n',
    '什么都没有': '',
    'HTML5 doctype': '<?xml version="1.0"?>\n<!DOCTYPE html>\n',
    'HTML 4.01 Transitional（quirks）':
        '<!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 4.01 Transitional//EN">\n',
    'XHTML 1.0 Transitional（limited-quirks）':
        '<?xml version="1.0"?>\n<!DOCTYPE html PUBLIC '
        '"-//W3C//DTD XHTML 1.0 Transitional//EN" '
        '"http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">\n',
  };

  SanitizedChapterHtml serve(String chapter) =>
      ReaderResourceSanitizer.buildChapterHtml(
        Uint8List.fromList(utf8.encode(chapter)),
        mergedImagesHtml: '<img src="a.png">',
        headStart: '<style id="fushi-cloak"></style>',
        headEnd: '<style>body{margin:0}</style>',
        contentLanguage: 'ja',
      );

  int doctypeCount(String html) =>
      RegExp('<!doctype', caseSensitive: false).allMatches(html).length;

  preambles.forEach((String name, String preamble) {
    test('整章下发恒以标准模式 doctype 开头：$name', () {
      final String chapter = '$preamble$body';
      final SanitizedChapterHtml served = serve(chapter);
      final String html = utf8.decode(served.bytes);

      expect(html, startsWith(doctype));
      // 作者自带的声明原样留在后面（HTML 解析器忽略第二个 DOCTYPE），前置的只有一个。
      expect(doctypeCount(html), doctypeCount(chapter) + 1);

      // 离线建的映射表与下发那份逐项相同。
      final ChapterTextMap offline = ReaderResourceSanitizer.chapterTextMap(
        chapter,
      )!;
      final ChapterTextMap online = served.textMap!;
      expect(online.matchableText, offline.matchableText);
      expect(online.studyUnitCount, offline.studyUnitCount);
      expect(online.matchableLength, offline.matchableLength);
      // 表格里的字、注音的基字都在映射表里。
      expect(online.matchableText, contains('名前はまだ無い'));
      expect(online.matchableText, contains('猫'));
      for (int i = 0; i < online.matchableLength; i++) {
        final MatchableOffset at = MatchableOffset(i);
        expect(
          online.studySpanOfMatchable(at, at + 1),
          offline.studySpanOfMatchable(at, at + 1),
          reason: '可匹配偏移 $i',
        );
      }
    });
  });

  test('没有 <head> / <body> 的章节：注入内容前置到整篇之前，doctype 仍排第一', () {
    final String html = utf8.decode(serve('<p>a</p>').bytes);
    expect(html, startsWith(doctype));
    expect(doctypeCount(html), 1);
    expect(html, contains('fushi-cloak'));
    expect(html, contains('<img src="a.png">'));
  });

  test('单步片段入口不加 doctype', () {
    expect(ReaderResourceSanitizer.sanitizeXhtml('<p/>'), '<p></p>');
    expect(
      ReaderResourceSanitizer.injectReaderHead(
        '<html><head></head><body></body></html>',
        headStart: '<i>',
        headEnd: '<b>',
      ),
      isNot(contains('<!DOCTYPE')),
    );
    expect(
      ReaderResourceSanitizer.injectImagesAfterBodyOpen(
        '<body></body>',
        '<img>',
      ),
      isNot(contains('<!DOCTYPE')),
    );
    expect(
      ReaderResourceSanitizer.stripImageLoadingAttributes(
        '<img loading="lazy">',
      ),
      isNot(contains('<!DOCTYPE')),
    );
  });
}
