import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../../helpers/dart_decl_ast.dart';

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

  test(
    'presenting a payload on a live WebView reloads the window document',
    () {
      final String present = DartSource(
        source,
      ).bodyCode('loaderHostAdoptChapter');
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
      final String load = DartSource(window).bodyCode('load');
      expect(load, isNot(contains('|| _navigating) return;')));
      expect(load, contains('while (_navigating) {'));
      expect(load, contains('await inFlight.future;'));
      expect(load, contains('done.complete();'));
    },
  );

  test(
    'every state that unmounts the WebView releases its controller first',
    () {
      // 「本章未下载」/ 加载失败分支把 WebView 移出树；controller 不交还，之后
      // 换回正文时 _presentPayload 会拿已销毁的 controller 去 loadData。
      final DartSource page = DartSource(source);
      final List<AssignmentExpression> sites =
          nodesOf<AssignmentExpression>(page.unit)
              .where(
                (AssignmentExpression a) => const <String>{
                  '_loadFailed = true',
                  '_chapterNotDownloaded = true',
                }.contains(a.toSource()),
              )
              .toList();
      expect(sites, isNotEmpty);
      for (final AssignmentExpression site in sites) {
        final MethodInvocation call = site
            .thisOrAncestorOfType<MethodInvocation>()!;
        expect(call.methodName.name, 'setState');
        final ExpressionStatement statement =
            call.parent! as ExpressionStatement;
        final Block block = statement.parent! as Block;
        final int at = block.statements.indexOf(statement);
        expect(at, greaterThan(0));
        expect(
          block.statements[at - 1].toSource(),
          '_releaseWebView();',
          reason: site.toSource(),
        );
      }
    },
  );

  test(
    'the turn drain after a window load drops steps during a chapter switch',
    () {
      final String load = DartSource(window).bodyCode('load');
      expect(load, contains('if (_loadWaiters == 0) _navigator.drainTurns();'));
      expect(
        DartSource(navigator).bodyCode('drainTurns'),
        contains('canApply: _canApplyTurn,'),
      );
      expect(
        DartSource(navigator).bodyCode('_canApplyTurn'),
        contains(
          '_host.navHostAlive && !window.navigating && !_switchingChapter',
        ),
      );
    },
  );

  test('page image URLs carry the page session generation', () {
    final String build = DartSource(window).bodyCode('_buildDocument');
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
