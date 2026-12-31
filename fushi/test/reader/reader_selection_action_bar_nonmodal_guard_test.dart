import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

String _withoutLineComments(String source) => maskComments(source);

void main() {
  final String chrome = File(
    'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
  ).readAsStringSync();
  final String bar = <String>[
    '_handleSelectionMenu',
    '_buildSelectionActionBar',
    '_runSelectionAction',
  ].map(DartSource(chrome).bodyCode).join('\n');
  // G6：OverlayEntry 的持有与增删归 ReaderSelectionController。
  final String controller = File(
    'lib/src/pages/implementations/reader_fushi/controllers/reader_selection_controller.dart',
  ).readAsStringSync();
  final String controllerBar = <String>[
    'showActionBar',
    'takeActionBar',
    'removeActionBar',
  ].map(DartSource(controller).bodyCode).join('\n');

  group('BUG-1236 selection action bar stays non-modal', () {
    test('uses OverlayEntry and never showMenu/showDialog', () {
      final String code = _withoutLineComments(bar);
      expect(code, isNot(contains('showMenu')));
      expect(code, isNot(contains('showDialog')));
      expect(bar, contains('_selection.showActionBar('));
      final String controllerCode = _withoutLineComments(controllerBar);
      expect(controllerCode, isNot(contains('showMenu')));
      expect(controllerCode, isNot(contains('showDialog')));
      expect(controllerBar, contains('OverlayEntry(builder: builder)'));
      expect(controllerBar, contains('target.insert(entry)'));
      expect(controllerBar, contains('markNeedsBuild()'));
      // 锚点契约（2026-10-05）：正文 rect 与逐球手柄盒**分开**传给布局器。合并成一个矩形
      //（旧写法 `data.handlesRect ?? data.rect`）会把锚点也换成手柄并集 —— 横排时并集 top
      // 落在正文里、竖排页顶放不下时会翻到并集底端，面板于是压正文或掉到选区尾部下方。
      expect(bar, contains('mapToOverlay(data.rect)'));
      expect(bar, contains('mapToOverlay(data.handlesRect)'));
      expect(bar, contains('gripBoxes: gripBoxes'));
      expect(bar, isNot(contains('handlesRect ?? data.rect')));
      expect(bar, contains('ReaderSelectionToolbarLayout('));
    });

    test('remove path disposes entry and clears payload', () {
      final String remove = DartSource(controller).bodyCode('removeActionBar');
      expect(remove, contains('remove()'));
      expect(remove, contains('dispose()'));
      expect(remove, contains('_actionBarEntry = null'));
      expect(remove, contains('_actionBarData = null'));
    });

    test('Android actions include lookup copy share and web search', () {
      expect(bar, contains("t.search, 'search'"));
      expect(bar, contains("t.copy, 'copy'"));
      expect(bar, contains("t.share, 'share'"));
      expect(bar, contains('t.selection_web_search'));
      expect(bar, contains("case 'share':"));
      expect(bar, contains("case 'webSearch':"));
      expect(
        RegExp(
          r'SelectionExternalActions\.instance\.shareText\(\s*data\.text\s*,?\s*\)',
        ).hasMatch(bar),
        isTrue,
      );
      expect(
        RegExp(
          r'SelectionExternalActions\.instance\.searchWeb\(\s*data\.text\s*,?\s*\)',
        ).hasMatch(bar),
        isTrue,
      );
      expect(bar, contains('t.selection_web_search_unavailable'));
      expect(bar, contains('await _clearReaderAppSelection()'));
    });
  });

  test('all selection convergence/lifecycle paths remove the bar', () {
    final String lookup = File(
      'lib/src/pages/implementations/reader_fushi/lookup.part.dart',
    ).readAsStringSync();
    final String page = File(
      'lib/src/pages/implementations/reader_fushi_page.dart',
    ).readAsStringSync();
    expect(
      DartSource(chrome).bodyCode('_clearReaderAppSelection'),
      contains('_selection.removeActionBar()'),
    );
    expect(
      DartSource(chrome).bodyCode('_hideReaderSelectionHandles'),
      contains('_selection.removeActionBar()'),
    );
    final String selected = DartSource(lookup).bodyCode('_handleTextSelected');
    expect(
      selected.indexOf('_selection.removeActionBar()'),
      lessThan(selected.indexOf('_mining.draft.clear()')),
    );
    expect(selected, contains('_selection.removeActionBar()'));
    expect(
      DartSource(page).bodyCode('dispose'),
      contains('_selection.dispose()'),
    );
    expect(
      DartSource(controller).bodyCode('dispose'),
      contains('removeActionBar();'),
    );
  });

  test(
    'ordinary Android native selection menu has all four requested actions',
    () {
      final DartSource web = DartSource.file(
        'lib/src/pages/implementations/reader_fushi/webview.part.dart',
      );
      final String menu = web.code(web.namedArgument('contextMenu'));
      expect(menu, startsWith('isWindowsPlatform'));
      expect(menu, contains('title: t.search'));
      expect(menu, contains('title: t.copy'));
      expect(menu, contains('title: t.share'));
      expect(menu, contains('title: t.selection_web_search'));
      expect(menu, contains('SelectionExternalActions'));
      expect(menu, isNot(contains('multiSelect')));
      expect(menu, isNot(contains('selectionMode')));
    },
  );
}
