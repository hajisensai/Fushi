import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_navigation_hero.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:material_ui/material_ui.dart';

/// 小说 / 漫画 / 视频 / 音乐导航面板共用的色块：三种外观、矮面板单行档、系统大字号、
/// 缺数据。
void main() {
  const Key card = ValueKey<String>('reader_nav_progress_card');
  const Key percent = ValueKey<String>('reader_nav_progress_percent');
  const Key bar = ValueKey<String>('reader_nav_progress_bar');

  Future<void> pump(
    WidgetTester tester,
    Widget hero, {
    String skin = 'material',
    double textScale = 1,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: <ThemeExtension<dynamic>>[
            FushiGlassTheme(
              FushiGlassMaterial.off,
              glassDesign: skin == 'apple',
            ),
            if (skin == 'eink') const FushiEinkTheme(true),
          ],
        ),
        home: Scaffold(
          body: MediaQuery.withClampedTextScaling(
            minScaleFactor: textScale,
            maxScaleFactor: textScale,
            child: Align(
              alignment: Alignment.topCenter,
              child: SizedBox(width: 368, child: hero),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Widget full({bool compact = false}) => ReaderNavigationHero(
    title: '長い章題がここに入ってもう一行くらい続いていく第三十一章',
    subtitle: '第 31 / 47 章 · 第 3 / 28 页',
    cover: const ColoredBox(color: Colors.teal),
    fraction: 0.5664,
    percentDecimals: 1,
    compact: compact,
    footer: const <Widget>[
      Text('69,689 / 123,039 字'),
      Text('音频 4:37:54 / 8:10:55'),
    ],
  );

  for (final String skin in <String>['material', 'apple', 'eink']) {
    for (final double scale in <double>[1, 2]) {
      testWidgets('$skin 字号 $scale：完整档与单行档都不溢出', (WidgetTester tester) async {
        await pump(tester, full(), skin: skin, textScale: scale);
        expect(tester.takeException(), isNull);
        expect(find.textContaining('56.6'), findsOneWidget);
        expect(find.text('第 31 / 47 章 · 第 3 / 28 页'), findsOneWidget);
        expect(find.text('69,689 / 123,039 字'), findsOneWidget);
        final double height = tester.getSize(find.byKey(card)).height;

        await pump(tester, full(compact: true), skin: skin, textScale: scale);
        expect(tester.takeException(), isNull);
        expect(find.textContaining('56.6'), findsOneWidget);
        expect(find.byKey(bar), findsOneWidget);
        expect(find.text('69,689 / 123,039 字'), findsNothing);
        expect(tester.getSize(find.byKey(card)).height, lessThan(height));
      });
    }
  }

  testWidgets('缺数据：不画百分比 / 进度条 / 读数，标题铺满整行', (WidgetTester tester) async {
    await pump(tester, full());
    final double withCover = tester
        .getTopLeft(find.byType(ReaderPanelHeroTitle))
        .dx;
    await pump(tester, const ReaderNavigationHero(title: '第一章'));
    expect(find.text('第一章'), findsOneWidget);
    expect(find.byKey(percent), findsNothing);
    expect(find.byKey(bar), findsNothing);
    expect(
      tester.getTopLeft(find.byType(ReaderPanelHeroTitle)).dx,
      lessThan(withCover),
      reason: '没有封面时不留封面的空位',
    );
  });

  testWidgets('音乐：方封面、有进度条、没有百分比', (WidgetTester tester) async {
    await pump(
      tester,
      const ReaderNavigationHero(
        title: '曲名',
        cover: ColoredBox(key: Key('cover'), color: Colors.teal),
        coverAspectRatio: 1,
        fraction: 0.1,
        showPercent: false,
      ),
    );
    expect(find.byKey(bar), findsOneWidget);
    expect(find.byKey(percent), findsNothing);
    expect(
      tester.getSize(find.byKey(const Key('cover'))),
      const Size.square(ReaderPanelHero.coverHeight),
    );
  });
}
