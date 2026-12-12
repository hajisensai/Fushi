import 'dart:io';

import 'package:test/test.dart';

import '../../helpers/source_guard.dart';

/// BUG-2884：换章时 WebView 一直挂在树上（onWebViewCreated 不会再来），
/// 只有页面换上装好的一章（`loaderHostAdoptChapter`，装载链见
/// `page/manga_chapter_loader.dart`）能把新章正文装进去；它漏掉重装，屏上就停在
/// 旧章文档，只有页码跟着变。真 WebView 行为由
/// `integration_test/manga_cross_chapter_itest.dart` 覆盖，这里钉住接线。
void main() {
  final String source = File(
    'lib/src/media/manga/reader/manga_fushi_page.dart',
  ).readAsStringSync();

  // 窗口文档装载归 MangaWindowDocumentLoader，翻页队列归 MangaReaderNavigator
  // （L4 第三轮 2/2）。
  final String window = File(
    'lib/src/media/manga/reader/page/manga_window_document_loader.dart',
  ).readAsStringSync();
  final String navigator = File(
    'lib/src/media/manga/reader/page/manga_reader_navigator.dart',
  ).readAsStringSync();

  String body(String src, String signature, String nextSignature) {
    final int start = src.indexOf(signature);
    expect(start, greaterThanOrEqualTo(0), reason: signature);
    final int end = src.indexOf(nextSignature, start);
    expect(end, greaterThan(start), reason: nextSignature);
    return src.substring(start, end);
  }

  test(
    'presenting a payload on a live WebView reloads the window document',
    () {
      final String present = methodBody(
        source,
        'Future<void> loaderHostAdoptChapter(MangaLoadedChapter chapter)',
      );
      final int installed = present.indexOf('_payload = payload;');
      final int reload = present.indexOf(
        'if (_controller != null) await _nav.window.load();',
      );
      final int ocrHandOff = present.indexOf('_ocr.onChapterPresented(');
      expect(installed, greaterThanOrEqualTo(0));
      expect(reload, greaterThan(installed));
      // 直读与已下载章同走这一条：重装窗口文档在交给 OCR（直读章在那里就停）
      // 之前，否则在线直读换章照样停在旧文档。
      expect(ocrHandOff, greaterThan(reload));
    },
  );

  test(
    'a reload requested while a window load is in flight is not dropped',
    () {
      final String load = methodBody(window, 'Future<void> load() async {');
      expect(load, isNot(contains('|| _navigating) return;')));
      expect(load, contains('while (_navigating) {'));
      expect(load, contains('await inFlight.future;'));
      expect(load, contains('done.complete();'));
    },
  );

  test('every state that unmounts the WebView releases its controller first', () {
    // 「本章未下载」/ 加载失败分支把 WebView 移出树；controller 不交还，之后
    // 换回正文时 _presentPayload 会拿已销毁的 controller 去 loadData。
    final RegExp unmount = RegExp(
      r'_loadFailed = true|_chapterNotDownloaded = true',
    );
    final List<RegExpMatch> sites = unmount.allMatches(source).toList();
    expect(sites, isNotEmpty);
    for (final RegExpMatch site in sites) {
      final int setStateAt = source.lastIndexOf('setState(', site.start);
      final String before = source.substring(
        source.lastIndexOf('\n', source.lastIndexOf('\n', setStateAt) - 1),
        setStateAt,
      );
      expect(
        before,
        contains('_releaseWebView();'),
        reason:
            'line ${'\n'.allMatches(source.substring(0, site.start)).length + 1}',
      );
    }
  });

  test(
    'the turn drain after a window load drops steps during a chapter switch',
    () {
      final String load = methodBody(window, 'Future<void> load() async {');
      expect(load, contains('if (_loadWaiters == 0) _navigator.drainTurns();'));
      expect(
        methodBody(navigator, 'void drainTurns() {'),
        contains('canApply: _canApplyTurn,'),
      );
      expect(
        body(navigator, 'bool _canApplyTurn() =>', ';'),
        contains(
          '_host.navHostAlive && !window.navigating && !_switchingChapter',
        ),
      );
    },
  );

  test('page image URLs carry the page session generation', () {
    final String build = body(
      window,
      '}) _buildDocument(',
      'MangaWindowNavigation _currentNavigation(',
    );
    expect(build, contains('version: _host.navHostPageSessionGeneration,'));
    expect(build, contains('scope: _host.navHostPageScope,'));
    expect(
      source,
      contains(
        'int get navHostPageSessionGeneration => _pageSessionGeneration;',
      ),
    );
    expect(
      '_pageSessionGeneration = ++_pageSessionGenerationCounter;'
          .allMatches(source)
          .length,
      1,
      reason: 'bumped exactly where a new page session is installed',
    );
  });

  test('page session generation is process-wide, not per reader instance', () {
    // 每个阅读器从 0 数时，先开卷 2 退出再开卷 1，两卷首页 URL 同为 `?v=1`，
    // WebView 把卷 2 的缓存页图端给卷 1。
    expect(source, contains('static int _pageSessionGenerationCounter = 0;'));
    expect(source, isNot(contains('_pageSessionGeneration++;')));
  });
}
