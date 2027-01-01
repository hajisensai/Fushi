import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_bridge.dart'
    show TtuTocEntry;
import 'package:fushi/src/reader/reader_audiobook_panel.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/i18n/strings.g.dart';

/// 有声书侧板没挂音频时的形态：导入空状态 + 章节列表 + 底部「音频与字幕」。挂着真实
/// 控制器的部分见 reader_audiobook_panel_controls_test.dart。
Widget _host(Widget child, {Size size = const Size(400, 800)}) => MaterialApp(
  home: Scaffold(
    body: Center(
      child: SizedBox(width: size.width, height: size.height, child: child),
    ),
  ),
);

ReaderAudiobookPanel _panel({
  List<TtuTocEntry> toc = const <TtuTocEntry>[],
  int currentSection = 0,
  Future<void> Function(int, String?)? onJump,
  VoidCallback? onImport,
  VoidCallback? onPickAlignment,
  VoidCallback? onTranscribe,
  VoidCallback? onOpenStudio,
}) => ReaderAudiobookPanel(
  controller: null,
  toc: toc,
  currentSection: currentSection,
  onJumpSection: onJump ?? (_, __) async {},
  title: 'Book',
  chapterLabel: null,
  coverPath: null,
  onAudioImport: onImport,
  onPickAlignment: onPickAlignment,
  onTranscribe: onTranscribe,
  onOpenAudiobookStudio: onOpenStudio,
);

void main() {
  setUpAll(() => LocaleSettings.setLocale(AppLocale.zhCn));

  Future<void> openSource(WidgetTester tester) async {
    await tester.tap(
      find.byKey(const ValueKey<String>('fushi_audiobook_source_toggle')),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('无控制器：空状态给导入入口，没有分段', (tester) async {
    await tester.pumpWidget(_host(_panel(onImport: () {})));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(ReaderPanelEmpty),
        matching: find.text(t.audio_import),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('reader_panel_tabs')),
      findsNothing,
    );
  });

  testWidgets('章节页列目录并标当前章，点击跳章', (tester) async {
    int jumped = -1;
    await tester.pumpWidget(
      _host(
        _panel(
          toc: const <TtuTocEntry>[
            TtuTocEntry(index: 0, label: '表紙'),
            TtuTocEntry(index: 3, label: '第一話'),
            TtuTocEntry(index: 7, label: '第二話'),
          ],
          currentSection: 5,
          onJump: (int i, String? _) async => jumped = i,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<ReaderPanelListItem>(find.byType(ReaderPanelListItem))
          .where((ReaderPanelListItem row) => row.current)
          .map((ReaderPanelListItem row) => row.title),
      <String>['第一話'],
    );
    await tester.tap(find.text('第二話'));
    await tester.pumpAndSettle();
    expect(jumped, 7);
  });

  testWidgets('底部「音频与字幕」收起时只有一行，展开后操作按回调显隐', (tester) async {
    await tester.pumpWidget(
      _host(_panel(onImport: () {}, onPickAlignment: () {})),
    );
    await tester.pumpAndSettle();
    expect(find.text(t.reader_audiobook_source_title), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('fushi_audiobook_panel_alignment')),
      findsNothing,
    );
    await openSource(tester);
    expect(
      find.byKey(const ValueKey<String>('fushi_audiobook_panel_alignment')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('fushi_audiobook_panel_transcribe')),
      findsNothing,
    );
  });

  testWidgets('「有声书工作室」按回调显隐，点了先关面板再开（BUG-5827）', (tester) async {
    final Finder studio = find.byKey(
      const ValueKey<String>('fushi_audiobook_panel_studio'),
    );
    await tester.pumpWidget(_host(_panel(onImport: () {})));
    await tester.pumpAndSettle();
    await openSource(tester);
    expect(studio, findsNothing, reason: '没有回调（不能进工作室）就不画');

    int opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: TextButton(
                key: const ValueKey<String>('push_panel'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => Scaffold(
                      body: SizedBox(
                        width: 400,
                        height: 800,
                        child: _panel(onOpenStudio: () => opened++),
                      ),
                    ),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey<String>('push_panel')));
    await tester.pumpAndSettle();
    await openSource(tester);
    expect(studio, findsOneWidget);
    expect(
      find.descendant(
        of: studio,
        matching: find.text(t.audiobook_studio_title),
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (Widget w) =>
            w is Semantics &&
            w.properties.identifier == 'fushi.reader.audiobook.studio',
      ),
      findsOneWidget,
    );
    await tester.tap(studio);
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(studio, findsNothing, reason: '先关面板再开工作室');
  });

  testWidgets('矮视口（整块面板单滚动）：手指落在章节列表上一路拖到底，末章完整可见 '
      '（k2ykdRRxC3：外层滚动套固定高度内层列表，外层够不到底）', (tester) async {
    const Size size = Size(400, 500); // < kReaderAudiobookPanelPinnedMinHeight
    await tester.pumpWidget(
      _host(
        _panel(
          toc: List<TtuTocEntry>.generate(
            30,
            (int i) => TtuTocEntry(index: i, label: 'Chapter $i'),
          ),
        ),
        size: size,
      ),
    );
    await tester.pumpAndSettle();
    // 只有一条竖向滚动：「正在播放」卡与章节同滚，没有内层列表抢手势。
    final List<ScrollableState> vertical = tester
        .stateList<ScrollableState>(
          find.descendant(
            of: find.byType(ReaderAudiobookPanel),
            matching: find.byType(Scrollable),
          ),
        )
        .where((ScrollableState s) => s.position.axis == Axis.vertical)
        .toList();
    expect(vertical, hasLength(1));

    final Finder list = find.byKey(
      const ValueKey<String>('fushi_audiobook_list'),
    );
    for (int i = 0; i < 40; i++) {
      // 落点永远在面板底部（章节列表区域）。
      await tester.dragFrom(
        tester.getRect(list).bottomCenter - const Offset(0, 40),
        const Offset(0, -300),
      );
      await tester.pumpAndSettle();
    }
    final Finder last = find.text('Chapter 29');
    expect(last, findsOneWidget);
    expect(
      tester.getRect(last).bottom,
      lessThanOrEqualTo(tester.getRect(list).bottom),
      reason: '末章要完整落在可视区内',
    );
  });

  for (final Size size in <Size>[
    const Size(400, 900),
    const Size(420, 760),
    const Size(768, 348),
  ]) {
    testWidgets('不溢出 @ $size', (tester) async {
      await tester.pumpWidget(
        _host(
          _panel(
            toc: List<TtuTocEntry>.generate(
              30,
              (int i) => TtuTocEntry(index: i, label: 'Chapter $i'),
            ),
          ),
          size: size,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
