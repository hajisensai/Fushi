import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/reader_engine_sources.dart';
import '../helpers/reader_js_event_source.dart';
import '../helpers/source_guard.dart';

// BUG-3049: route/bridge wiring guard. Actual DOM geometry and Android platform
// composition still require the device matrix; a source guard is not a UI test.
void main() {
  final String chrome = File(
    'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
  ).readAsStringSync();
  final String webview = readReaderSources(
    dart: const <String>[
      'lib/src/pages/implementations/reader_fushi/webview.part.dart',
    ],
    engine: const <String>['install', 'wheel_paged'],
  );

  final DartSource chromeSrc = DartSource(chrome);
  for (final (String, String) route in <(String, String)>[
    ('_presentSideSheet', 'showReaderSettingsSideDialog'),
    ('_presentSideSheet', 'showReaderSideSheet'),
    ('_openGallery', 'Navigator.push'),
    ('_openImageViewer', 'Navigator.push'),
    ('_openStatisticsCenter', 'Navigator.of'),
  ]) {
    test('${route.$1} clears selection before ${route.$2}', () {
      final String body = chromeSrc.bodyCode(route.$1);
      final int clear = body.indexOf('await _clearReaderAppSelection();');
      final int present = body.indexOf(route.$2);
      final int mountedGuard = body.indexOf('if (!mounted) return;', clear);
      expect(clear, greaterThanOrEqualTo(0));
      expect(present, greaterThan(clear));
      expect(
        mountedGuard,
        inInclusiveRange(clear, present),
        reason: '清选区 await 后、弹出 ${route.$2} 前必须检查 if (!mounted) return;',
      );
    });
  }

  test('late selection menu is rejected while a covering route owns input', () {
    final FunctionBody fn = chromeSrc.body('_handleSelectionMenu');
    final String body = chromeSrc.code(fn);
    expect(body, contains('ModalRoute.of(context)'));
    // 四个拒绝条件是同一个 if 的析取（格式化可能把它折成多行，钉去空白后的整条件）。
    final IfStatement guardIf = nodesOf<IfStatement>(fn).singleWhere(
      (IfStatement stmt) =>
          compactCode(chromeSrc.code(stmt.expression)) ==
          '_panel.sideSheetOpen||_panel.sessionOpen||_studyClock.modalHeld||'
              '(owner!=null&&!owner.isCurrent)',
    );
    final String guardThen = chromeSrc.code(guardIf.thenStatement);
    expect(guardThen, contains('await _clearReaderAppSelection();'));
    expect(nodesOf<ReturnStatement>(guardIf.thenStatement), isNotEmpty);
    expect(
      guardIf.end,
      lessThan(callsNamed(fn, 'showActionBar').single.offset),
    );
  });

  test(
    'JS clear notification removes host controls without a JS clear loop',
    () {
      final String source = maskComments(webview);
      final String handler = readerJsEventCaseBody(
        source,
        'ReaderSelectionCleared',
      );
      expect(handler, contains('_selection.removeActionBar()'));
      expect(handler, isNot(contains('_clearReaderAppSelection')));
      expect(handler, isNot(contains('evaluateJavascript')));
    },
  );

  test('host teardown clears both the entry and its cached action payload', () {
    final String controller = File(
      'lib/src/pages/implementations/reader_fushi/controllers/'
      'reader_selection_controller.dart',
    ).readAsStringSync();
    final String body = maskComments(
      methodBody(controller, 'void removeActionBar() {'),
    );
    expect(body, contains('remove()'));
    expect(body, contains('dispose()'));
    expect(body, contains('_actionBarEntry = null'));
    expect(body, contains('_actionBarData = null'));
    expect(controller, contains('ReaderMenuSelection? _actionBarData;'));
    expect(
      controller,
      isNot(contains('_actionBarSectionIndex')),
      reason: '章号和选区共用同一份快照，撤掉时不能残留独立写入的旧章号',
    );
  });
  test('all audio modal routes await the shared selection boundary', () {
    final String clock = File(
      'lib/src/pages/implementations/reader_fushi/controllers/'
      'reader_study_clock_controller.dart',
    ).readAsStringSync();
    final String shell = File(
      'lib/src/pages/implementations/reader_fushi_page.dart',
    ).readAsStringSync();
    final String audiobook = File(
      'lib/src/pages/implementations/reader_fushi/audiobook.part.dart',
    ).readAsStringSync();
    final String tts = File(
      'lib/src/pages/implementations/reader_fushi/tts.part.dart',
    ).readAsStringSync();
    final String boundary = maskComments(
      methodBody(clock, 'Future<T?> whilePaused<T>('),
    );
    // 选区边界由主壳装配进阅读计时 controller（G6）。
    expect(
      maskComments(shell),
      contains('beforeCover: _clearReaderAppSelection,'),
    );
    final int lock = boundary.indexOf('_modalDepth++');
    final int clear = boundary.indexOf('await _beforeCover();');
    final int show = boundary.indexOf('return await body();');
    final int mountedGuard = boundary.indexOf(
      'if (!_isMounted()) return null;',
      clear,
    );
    expect(lock, greaterThanOrEqualTo(0));
    expect(clear, greaterThan(lock));
    expect(show, greaterThan(clear));
    expect(
      mountedGuard,
      inInclusiveRange(clear, show),
      reason: 'await _beforeCover() 后、body() 前必须检查 mounted',
    );
    expect(boundary, contains('finally'));
    expect(boundary, contains('_modalDepth--;'));
    for (final (String, String) route in <(String, String)>[
      (audiobook, 'Future<void> _openAudioImportDialog('),
      (audiobook, 'Future<void> _openSrtBookReimport('),
      (chrome, 'Future<void> _openAlignmentImportDialog('),
      (chrome, 'Future<void> _transcribeFromAudiobookPanel('),
      (tts, 'Future<void> _openListenEntry('),
      (tts, 'Future<void> _openTtsStudio('),
      (tts, 'Future<void> _openTtsVoiceSettings('),
      (tts, 'Future<void> _openTtsVoiceQuickSwitch('),
    ]) {
      expect(
        maskComments(methodBody(route.$1, route.$2)),
        contains('_studyClock.whilePaused('),
        reason: route.$2,
      );
    }
    // M3E: the audiobook panel is one kind of the shared reader panel. Its
    // clock hold is `ReaderPanelController.attach` (see the study-clock guard) and its
    // selection boundary is the `_presentSideSheet` route entry asserted above.
    expect(
      maskComments(methodBody(chrome, 'Future<void> _showAppearanceSheet(')),
      contains('_kReaderPanelAudiobook'),
    );
    final String panel = maskComments(
      methodBody(chrome, 'Future<void> _openReaderPanel('),
    );
    expect(panel, contains('_panel.attach(notifier)'));
    expect(panel, contains('await _presentSideSheet('));
    // The unbound-audio branch must not bypass teardown in either input route:
    // both the header button and the B shortcut open the listen entry (TTS /
    // import), whose import choice goes on to the bounded import dialog.
    expect(audiobook, contains('await _openSrtBookReimport();'));
    final String caret = File(
      'lib/src/pages/implementations/reader_fushi/caret.part.dart',
    ).readAsStringSync();
    expect(caret, contains('_openListenEntry()'));
    expect(chrome, contains(': _openListenEntry,'));
    expect(
      maskComments(methodBody(tts, 'Future<void> _openListenEntry(')),
      contains('await _openAudioImportDialog();'),
    );
  });

  test(
    'grip movement removes only the host bar, not the moving DOM target',
    () {
      final String source = maskComments(webview);
      final String handler = readerJsEventCaseBody(
        source,
        'ReaderSelectionDragStarted',
      );
      expect(handler, contains('_selection.removeActionBar()'));
      expect(handler, isNot(contains('_clearReaderAppSelection')));
      expect(handler, isNot(contains('evaluateJavascript')));
    },
  );

  test('toolbar anchors on the text rect and dodges each grip box', () {
    final String bar = maskComments(
      methodBody(chrome, 'Widget _buildSelectionActionBar('),
    );
    // 锚点是选区正文（data.rect）；手柄盒只是**要避开的障碍**。两者不能合并成一个矩形：
    // 合并（`handlesRect ?? rect`）会让横排把手柄并集的 top（落在正文里）当锚点、竖排
    // 页顶翻到并集底端 —— 面板从选区头部掉到选区尾部下方。
    expect(bar, contains('mapToOverlay(data.rect)'));
    expect(bar, contains('mapToOverlay(data.handlesRect)'));
    expect(bar, isNot(contains('handlesRect ?? data.rect')));
    // 两个球的盒子各自映射后交给布局器（并集 bbox 会把两球之间的正文空白也算成障碍）。
    expect(bar, contains('data.handlesBoxes'));
    expect(bar, contains('gripBoxes: gripBoxes'));
    expect(bar, contains('selectionRect: selectionRect'));
    expect(bar, contains('webBox.localToGlobal('));
    expect(bar, contains('overlayBox.globalToLocal(topGlobal)'));
    expect(bar, contains('overlayBox.globalToLocal(bottomGlobal)'));
    expect(bar, contains('ReaderSelectionToolbarLayout('));
    expect(bar, contains('safeInsets: MediaQuery.paddingOf(overlayContext)'));
    // 定位必须完全交给布局器：不得回到「假定 48px 高度 + 首字顶边 + 手柄预留」那套手算
    // （上游 glass 分支仍会用到 `barHeight`，但那只服务胶囊形状，不参与定位）。
    expect(bar, isNot(contains('double top =')));
    expect(bar, isNot(contains('handleReserve')));
    expect(bar, isNot(contains('selectionTop')));
    expect(bar, isNot(contains('selectionBottom')));
  });

  // 新字段的发送端要有守卫咬住：删掉这一行时，行为 harness（37 场景）仍然全绿 —— 所以
  // 「harness 绿」不能证明 emit→parse→map 这条新链路被锁住（HBK-AUDIT-200 同批发现）。
  test('selection menu payload carries per-grip boxes', () {
    final String scripts = readReaderSources(
      dart: const <String>['lib/src/reader/reader_selection_scripts.dart'],
      engine: const <String>['selection', 'long_press_drag'],
    );
    final int send = scripts.indexOf(
      'payload.handlesBoxes = this.selectionHandlesBoxes();',
    );
    expect(
      send,
      greaterThanOrEqualTo(0),
      reason: 'onSelectionMenu payload 必须带出两球各自的盒',
    );
    final int dev = scripts.indexOf(
      'payload.handlesRect = this.selectionHandlesRect();',
    );
    expect(dev, greaterThanOrEqualTo(0));
    expect(
      scripts.indexOf('handlesBoxes', dev),
      greaterThan(send),
      reason: 'handlesBoxes 必须紧跟同一段 payload 装配，不散落他处',
    );
    final String boxes = methodBody(
      scripts,
      'selectionHandlesBoxes: function(',
      lexicon: SourceLexicon.js,
    );
    expect(boxes, contains('getBoundingClientRect()'));
    expect(boxes, contains('boxes.push('));
  });
}
