import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_chapter_head.dart';
import 'package:fushi/src/reader/reader_engine_bundle.dart';
import 'package:fushi/src/reader/reader_layout_geometry.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_resource_sanitizer.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../helpers/reader_engine_js_fixture.dart';

/// 章节 `<head>`：缓存的那一半不带窗口几何，下发时才填；引擎脚本的 URL 随内容变。
void main() {
  ReaderLayoutGeometry geometry({double width = 420.4, double height = 760}) =>
      ReaderLayoutGeometry(
        chromeTopInset: 40,
        chromeBottomInset: 12,
        chromeLeftInset: 8,
        chromeRightInset: 6,
        pageWidth: width,
        pageHeight: height,
        marginTop: 3,
        marginBottom: 4,
        marginLeft: 5,
        marginRight: 6,
      );
  String live(
    ReaderLayoutGeometry g, {
    ReaderViewMode? mode,
    ReaderSpreadLayout spread = ReaderSpreadLayout.single,
  }) => ReaderChapterHead.liveScripts(
    mode: mode ?? ReaderViewMode.paginated,
    verticalWriting: true,
    geometry: g,
    spread: spread,
    columnGapPx: 30,
    engineUrl: 'https://fushi.local/reader-engine/x.js',
  );
  Map<String, Object?> hintOf(String html) =>
      jsonDecode(
            RegExp(r'applyHint\((\{.*?\})\);</script>').firstMatch(html)![1]!,
          )
          as Map<String, Object?>;
  Uint8List cached(String chapter) => ReaderResourceSanitizer.buildChapterHtml(
    utf8.encode(chapter),
    mergedImagesHtml: '',
    headStart: ReaderChapterHead.cachedStart,
    headEnd: '<style id="fushi-reader-style"></style>',
    contentLanguage: 'ja',
  ).bytes;

  test('同一份缓存字节按每次下发时的窗口填几何，缓存本身不带几何', () {
    final Uint8List bytes = cached(
      '<html><head><title>t</title></head><body><p>本文</p></body></html>',
    );
    expect(utf8.decode(bytes), isNot(contains('applyHint({')));
    final String before = utf8.decode(
      ReaderChapterHead.splice(bytes, live(geometry())),
    );
    final String resized = utf8.decode(
      ReaderChapterHead.splice(bytes, live(geometry(width: 900, height: 500))),
    );
    expect(hintOf(before)['dartPageWidth'], 420);
    expect(hintOf(resized)['dartPageWidth'], 900);
    expect(hintOf(resized)['dartPageHeight'], 500);
    // 除了那一段，两次下发的字节相同；正文一字不动。
    expect(
      before.replaceFirst(live(geometry()), ''),
      resized.replaceFirst(live(geometry(width: 900, height: 500)), ''),
    );
    expect(before, contains('<p>本文</p>'));
  });

  test('左右让位与一屏几页随几何一起下发', () {
    final Map<String, Object?> single = hintOf(live(geometry()));
    expect(single['chromeLeftInset'], 8);
    expect(single['chromeRightInset'], 6);
    expect(single['pagesPerScreen'], 1);
    for (final ReaderSpreadLayout spread in <ReaderSpreadLayout>[
      ReaderSpreadLayout.horizontalDouble,
      ReaderSpreadLayout.verticalDouble,
    ]) {
      final Map<String, Object?> hint = hintOf(
        live(geometry(), spread: spread),
      );
      expect(hint['pagesPerScreen'], 2, reason: '$spread');
      expect(hint['pageGapPx'], 30, reason: '$spread');
    }
  });

  test('几何的键与取整和引擎 config 完全一致（两边不同就要多排一次整章）', () {
    final Map<String, Object?> config = readerEngineFixtureConfig(
      ReaderViewMode.continuous,
    ).toJson();
    final ReaderLayoutGeometry g = readerEngineFixtureConfig(
      ReaderViewMode.continuous,
    ).layout;
    final Map<String, Object?> hint = hintOf(
      live(g, mode: ReaderViewMode.continuous),
    );
    for (final String key in g.toJson().keys) {
      expect(hint[key], config[key], reason: key);
    }
    expect(hint['viewMode'], config['viewMode']);
    for (final String name in <String>[
      'bottomOverlapPx',
      'trailingSpacerHeightCss',
      'trailingSpacerWidthCss',
    ]) {
      expect(hint[name], ReaderEngineConstants.values[name], reason: name);
    }
  });

  test('这一段排在书自己的 meta（书内 CSP）之前；没有 <head> 的章也带', () {
    final String html = utf8.decode(
      ReaderChapterHead.splice(
        cached(
          '<html><head><meta http-equiv="Content-Security-Policy" '
          'content="script-src \'none\'"/></head><body>x</body></html>',
        ),
        live(geometry()),
      ),
    );
    final int engine = html.indexOf('<script defer src=');
    expect(html.indexOf('id="fushi-cloak"'), lessThan(engine));
    expect(html.indexOf('window.__fushiReaderGeometry ='), lessThan(engine));
    expect(engine, lessThan(html.indexOf('applyHint({')));
    expect(
      html.indexOf('applyHint({'),
      lessThan(html.indexOf('Content-Security-Policy')),
    );
    expect(
      utf8.decode(
        ReaderChapterHead.splice(cached('<p>断片</p>'), live(geometry())),
      ),
      contains('<script defer src='),
    );
  });

  test('没有占位的字节原样返回', () {
    final Uint8List plain = utf8.encode('<p>x</p>');
    expect(ReaderChapterHead.splice(plain, 'y'), same(plain));
  });

  group('引擎脚本 URL', () {
    test('按 mode 各一份，路径带内容哈希，只认当前内容的路径', () {
      final Set<String> paths = <String>{};
      for (final ReaderViewMode mode in ReaderViewMode.values) {
        final ReaderEngineScript script = ReaderEngineBundle.script(mode);
        expect(paths.add(script.urlPath), isTrue);
        expect(
          script.urlPath,
          matches(
            RegExp('^/reader-engine/${mode.storedName}\\.[0-9a-f]{16}\\.js\$'),
          ),
        );
        expect(
          ReaderEngineBundle.scriptForUrlPath(script.urlPath),
          same(script),
        );
        expect(utf8.decode(script.bytes), ReaderEngineBundle.source(mode));
      }
      expect(
        ReaderEngineBundle.scriptForUrlPath(
          '/reader-engine/paginated.0000000000000000.js',
        ),
        isNull,
      );
      expect(ReaderEngineBundle.scriptForUrlPath('/epub/x.js'), isNull);
    });
  });
}
