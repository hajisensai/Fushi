import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart';
import 'package:fushi/src/reader/reader_status_bar_layout.dart';
import 'package:fushi/src/reader/reader_status_footer.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';

import '../helpers/driven_reader_page.dart';

/// 滚动时每次进度采样只重建进度部件：以前每个样本都 `setState` 整个阅读器页
/// （正文就绪后约 600 个 widget），连续模式滚动中逐样本触发。收窄之后还要证明每个读
/// 进度的部件都仍然跟着变（「快了但旧了」）。
void main() {
  for (final ReaderViewMode mode in ReaderViewMode.values) {
    testWidgets('${mode.storedName}：一次进度采样不重建阅读器页，读数照常更新', (
      WidgetTester tester,
    ) async {
      final DrivenReaderPage reader = await DrivenReaderPage.pump(
        tester,
        viewMode: mode,
      );
      await reader.completeRestore();
      await reader.scrollTo(100);
      expect(_footer(tester).currentChars, 100);
      expect(
        _footer(tester).totalChars,
        DrivenReaderPage.chapterCount * DrivenReaderPage.chapterChars,
      );

      final Element page = tester.element(find.byType(ReaderFushiPage));
      int rebuilt = 0;
      int pageRebuilds = 0;
      final RebuildDirtyWidgetCallback? previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (Element e, bool _) {
        rebuilt++;
        if (identical(e, page)) pageRebuilds++;
      };
      final List<int> perSample = <int>[];
      try {
        for (int i = 2; i <= 6; i++) {
          rebuilt = 0;
          await reader.scrollTo(i * 100);
          perSample.add(rebuilt);
          expect(_footer(tester).currentChars, i * 100, reason: '读数落后于采样');
        }
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      expect(ReaderFushiSource.readerSettings!.viewMode, mode);
      expect(pageRebuilds, 0, reason: '进度采样不得 setState 整页');
      expect(perSample.every((int n) => n < 120), isTrue, reason: '$perSample');
      await reader.close();
    });
  }

  testWidgets('同一 xhtml 里跨过目录锚点：顶栏章名跟着换', (WidgetTester tester) async {
    final DrivenReaderPage reader = await DrivenReaderPage.pump(
      tester,
      toc: const <({String label, String href})>[
        (label: '第一話', href: 'c0.xhtml#a1'),
        (label: '第二話', href: 'c0.xhtml#a2'),
      ],
      chapterBody:
          '<h2 id="a1"></h2><p>${'字' * 500}</p>'
          '<h2 id="a2"></h2><p>${'字' * 500}</p>',
    );
    await reader.completeRestore();
    await reader.scrollTo(100);
    expect(_topBar(tester).subtitle, '第一話');
    await reader.scrollTo(700);
    expect(_topBar(tester).subtitle, '第二話');
    await reader.close();
  });

  testWidgets('页眉的本章页码跟着分页引擎的回报变', (WidgetTester tester) async {
    final DrivenReaderPage reader = await DrivenReaderPage.pump(
      tester,
      viewMode: ReaderViewMode.paginated,
    );
    await tester.runAsync(
      () => ReaderFushiSource.instance.setStatusBarLayout(
        ReaderStatusBarLayout.fromSlots(
          const <ReaderStatusBarSlot, List<ReaderStatusBarItem>>{
            ReaderStatusBarSlot.headerLeft: <ReaderStatusBarItem>[
              ReaderStatusBarItem.chapterPage,
            ],
          },
        ),
      ),
    );
    reader.pageInfo = (3, 12);
    await reader.completeRestore();
    await reader.scrollTo(200);
    Finder header(String text) => find.descendant(
      of: find.byKey(const ValueKey<String>('fushi_status_header')),
      matching: find.textContaining(text),
    );
    expect(header('3'), findsOneWidget);
    reader.pageInfo = (4, 12);
    await reader.scrollTo(300);
    expect(header('4'), findsOneWidget);
    await reader.close();
  });
}

ReaderStatusFooter _footer(WidgetTester tester) =>
    tester.widget<ReaderStatusFooter>(find.byType(ReaderStatusFooter));

/// 顶栏收起时在 Offstage 里，内容照常跟着变。
FushiFloatingTopBar _topBar(WidgetTester tester) =>
    tester.widget<FushiFloatingTopBar>(
      find.byType(FushiFloatingTopBar, skipOffstage: false).first,
    );
