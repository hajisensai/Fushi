import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/reader/reader_page_spread.dart';
import 'package:fushi/src/reader/reader_panel_inset.dart';
import 'package:fushi/src/reader/reader_status_footer.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/driven_reader_page.dart';

/// 侧板开合时阅读器页的编排：真的挂起阅读器页，看它给正文引擎下发了什么。引擎收到之后
/// 位置漂不漂移是 `reader_viewport_inset_chrome_test.dart` 的事。
void main() {
  const double windowWidth = 1280;

  Future<DrivenReaderPage> open(
    WidgetTester tester,
    ReaderViewMode mode, {
    ReaderPageSpread spread = ReaderPageSpread.single,
    String writingMode = 'vertical-rl',
  }) async {
    final DrivenReaderPage reader = await DrivenReaderPage.pump(
      tester,
      viewMode: mode,
      seed: (FushiDatabase db, PreferencesRepository prefs) =>
          prefs.setReaderToolbarStyle('docked'),
      wrapPage: (Widget page) => ReaderPanelInsetHost(child: page),
    );
    await tester.runAsync(() async {
      await ReaderFushiSource.readerSettings!.setPageSpread(spread);
      await ReaderFushiSource.readerSettings!.setWritingMode(writingMode);
    });
    await reader.completeRestore();
    await reader.settle();
    reader.evaluated.clear();
    return reader;
  }

  List<double> widths(DrivenReaderPage reader) => <double>[
    for (final String js in reader.evaluated)
      if (js.contains('.updatePageSize('))
        double.parse(js.split('.updatePageSize(').last.split(',').first),
  ];
  int count(DrivenReaderPage reader, String needle) =>
      reader.evaluated.where((String js) => js.contains(needle)).length;

  final Finder panel = find.byKey(
    const ValueKey<String>('fushi_reader_side_sheet'),
  );
  final Finder rail = find.byKey(
    const ValueKey<String>('fushi_reader_panel_switcher'),
  );

  Future<void> openPanel(WidgetTester tester, DrivenReaderPage reader) async {
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi_reader_settings_button')),
    );
    await reader.settle(rounds: 8);
    expect(panel, findsOneWidget);
  }

  Future<void> closePanel(WidgetTester tester, DrivenReaderPage reader) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await reader.settle(rounds: 8);
    expect(panel, findsNothing);
  }

  for (final ReaderViewMode mode in ReaderViewMode.values) {
    testWidgets('${mode.storedName}：开一次、关一次各重排一次，先采锚再改尺寸', (
      WidgetTester tester,
    ) async {
      final DrivenReaderPage reader = await open(tester, mode);
      await openPanel(tester, reader);
      final double narrow = widths(reader).single;
      expect(narrow, lessThanOrEqualTo(tester.getRect(rail).left));
      expect(narrow, greaterThan(windowWidth / 2));
      expect(count(reader, '.beginViewportResize('), 1);
      expect(
        reader.evaluated.indexWhere(
          (String js) => js.contains('.beginViewportResize('),
        ),
        lessThan(
          reader.evaluated.indexWhere(
            (String js) => js.contains('.updatePageSize('),
          ),
        ),
      );
      // 底栏 / 状态行跟着正文区走，不被面板盖住。
      final Rect footer = tester.getRect(find.byType(ReaderStatusFooter));
      expect(footer.right, lessThanOrEqualTo(narrow + 0.5));

      // 面板间切换：宽度不变，不重排。
      reader.evaluated.clear();
      await tester.tap(
        find.byKey(
          const ValueKey<String>('fushi_reader_panel_switch_statistics'),
        ),
      );
      await reader.settle(rounds: 8);
      expect(widths(reader), isEmpty);
      expect(count(reader, '.beginViewportResize('), 0);

      await closePanel(tester, reader);
      expect(widths(reader), <double>[windowWidth]);
      expect(count(reader, '.beginViewportResize('), 1);
      await reader.close();
    });
  }

  testWidgets('自动双页被挤成单页：整章重载一次，不再叠一次原地重排', (WidgetTester tester) async {
    final DrivenReaderPage reader = await open(
      tester,
      ReaderViewMode.paginated,
      spread: ReaderPageSpread.auto,
      // 竖排的自动档恒为单页，只有横排才有双页可挤。
      writingMode: 'horizontal-tb',
    );
    final int loads = reader.documentLoads;
    await openPanel(tester, reader);
    expect(reader.documentLoads, loads + 1);
    expect(widths(reader), isEmpty);
    await reader.finishLoad();
    await reader.completeRestore();
    await reader.settle(rounds: 8);
    expect(widths(reader), isEmpty, reason: '新文档已按窄宽排版');
    await closePanel(tester, reader);
    expect(reader.documentLoads, loads + 2);
    await reader.finishLoad();
    await reader.completeRestore();
    expect(widths(reader), isEmpty);
    await reader.close();
  });

  testWidgets('窄窗的底部 sheet 不让位', (WidgetTester tester) async {
    final DrivenReaderPage reader = await open(
      tester,
      ReaderViewMode.continuous,
    );
    tester.view.physicalSize = const Size(560, 900);
    await reader.settle(rounds: 8);
    reader.evaluated.clear();
    await openPanel(tester, reader);
    expect(rail, findsNothing);
    expect(widths(reader), isEmpty);
    await closePanel(tester, reader);
    expect(widths(reader), isEmpty);
    await reader.close();
  });

  testWidgets('面板开着拖窗口：按同一比例继续让位，关掉后回到整窗', (WidgetTester tester) async {
    final DrivenReaderPage reader = await open(
      tester,
      ReaderViewMode.continuous,
    );
    await openPanel(tester, reader);
    reader.evaluated.clear();
    tester.view.physicalSize = const Size(1500, 800);
    await reader.settle(rounds: 8);
    expect(widths(reader).last, lessThanOrEqualTo(tester.getRect(rail).left));
    await closePanel(tester, reader);
    expect(widths(reader).last, 1500);
    await reader.close();
  });
}
