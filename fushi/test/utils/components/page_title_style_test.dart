// 页面大标题的定值（2026-12-22 所有者拍板：字号 / 粗细 / 颜色不再可调，恒为规范值）：
// MD3 页头大字（fushiMastheadTitleStyle）、Apple 大标题（fushiAppleNavTitleStyle、页头
// 几何的收起比例）、页头胶囊 / 设置页头 / 顶栏 / 内联小标题，字阶与字重是各档出厂值，
// 颜色一律正文色（fushiPageTitleColorOf）。
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial;
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart'
    show buildFushiThemeData;
import 'package:fushi/src/utils/components/fushi_page_masthead.dart';
import 'package:fushi/src/settings/settings_kit_core.dart'
    show SettingsKitStyle;
import 'package:fushi/src/utils/components/fushi_floating_page_chrome.dart'
    show FushiPageChromeTitle;
import 'package:fushi/src/utils/components/fushi_page_title_metrics.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiAppBar, FushiAppleNavBar;
import 'package:fushi/src/utils/components/library_section_tab.dart';
import 'package:material_ui/material_ui.dart';

ThemeData _theme({required bool apple}) => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
  textTheme: Typography.material2021().black,
  glass: FushiGlassMaterial.off,
  glassDesign: apple,
);

/// 在手机尺寸（compact）下按 [theme] 取一个 context 交给 [read]。
Future<T> _read<T>(
  WidgetTester tester,
  ThemeData theme,
  T Function(BuildContext context) read,
) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  late T result;
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: Builder(
        builder: (BuildContext context) {
          result = read(context);
          return const SizedBox.shrink();
        },
      ),
    ),
  );
  // 同一测试里换主题时 MaterialApp 走主题过渡（AnimatedTheme）：等过渡走完再读。
  await tester.pumpAndSettle();
  return result;
}

void main() {
  group('MD3 页头大字', () {
    // 2026-12-15 用户拍板页头大字整体缩小：手机 46 → 34、二级 34 → 26、收起 28 → 24。
    testWidgets('出厂：手机 34 / w900 / 正文色', (WidgetTester tester) async {
      final ThemeData theme = _theme(apple: false);
      final ({TextStyle style, Color ink}) r = await _read(
        tester,
        theme,
        (BuildContext context) => (
          style: fushiMastheadTitleStyle(context, compact: true),
          ink: fushiMastheadPaletteOf(context).ink,
        ),
      );
      expect(r.style.fontSize, 34);
      expect(r.style.fontWeight, FontWeight.w900);
      expect(r.style.color, r.ink);
    });

    testWidgets('二级页（设置分类页）：手机 26 / w700 / 正文色', (WidgetTester tester) async {
      final ({TextStyle style, Color ink}) r = await _read(
        tester,
        _theme(apple: false),
        (BuildContext context) => (
          style: fushiMastheadTitleStyle(
            context,
            compact: true,
            tier: FushiPageTitleTier.section,
          ),
          ink: fushiMastheadPaletteOf(context).ink,
        ),
      );
      expect(r.style.fontSize, 26);
      expect(r.style.fontWeight, FontWeight.w700);
      expect(r.style.color, r.ink);
    });
  });

  group('Apple 大标题', () {
    testWidgets('手机 34 / w700 / 正文色', (WidgetTester tester) async {
      final ({TextStyle style, Color ink}) r = await _read(
        tester,
        _theme(apple: true),
        (BuildContext context) => (
          style: fushiAppleNavTitleStyle(context, compact: true),
          ink: fushiMastheadPaletteOf(context).ink,
        ),
      );
      expect(r.style.fontSize, 34);
      expect(r.style.fontWeight, FontWeight.w700);
      expect(r.style.color, r.ink);
    });

    test('收起态小标题与大标题同比例缩放：缩放终点恒为 17 / 34', () {
      final FushiMastheadGeometry geometry = FushiMastheadGeometry(
        compact: true,
        width: 390,
        leading: Size.zero,
        title: const Size(120, 41),
        titleBaseline: 8,
        titleInkCenter: 21,
        titleLineHeight: 41,
        badge: Size.zero,
        switcher: Size.zero,
        switchBaseline: 0,
        actions: Size.zero,
        primary: Size.zero,
        secondary: Size.zero,
        apple: true,
      );
      expect(geometry.titleScaleAt(1), closeTo(17 / 34, 1e-9));
    });
  });

  group('其余页面标题出口（大标题之外：内联小标题 / 顶栏 / 页头胶囊 / 设置页头）', () {
    testWidgets('MD3 页头胶囊 titleLarge w700 正文色', (WidgetTester tester) async {
      final ({TextStyle style, TextStyle base, Color ink}) r = await _read(
        tester,
        _theme(apple: false),
        (BuildContext context) => (
          style: FushiPageChromeTitle.titleStyleOf(context),
          base: Theme.of(context).textTheme.titleLarge!,
          ink: fushiMastheadPaletteOf(context).ink,
        ),
      );
      expect(r.style.fontSize, r.base.fontSize);
      expect(r.style.fontWeight, FontWeight.w700);
      expect(r.style.color, r.ink);
    });

    for (final bool apple in <bool>[false, true]) {
      testWidgets('${apple ? 'Apple' : 'MD3'}：设置页头两档用主题对应字阶的字号、正文色', (
        WidgetTester tester,
      ) async {
        final SettingsKitStyle kit = apple
            ? SettingsKitStyle.apple
            : SettingsKitStyle.expressive;
        final ({List<TextStyle> tiers, List<TextStyle> styles, Color ink}) r =
            await _read(tester, _theme(apple: apple), (BuildContext context) {
              final (TextStyle expanded, TextStyle collapsed, TextStyle _) = kit
                  .headerTextStyles(context);
              final TextTheme text = Theme.of(context).textTheme;
              return (
                tiers: <TextStyle>[
                  (apple ? text.headlineLarge : text.headlineSmall)!,
                  (apple ? text.titleLarge : text.titleMedium)!,
                ],
                styles: <TextStyle>[expanded, collapsed],
                ink: fushiMastheadPaletteOf(context).ink,
              );
            });
        for (int i = 0; i < r.styles.length; i++) {
          expect(r.styles[i].fontSize, r.tiers[i].fontSize, reason: 'slot $i');
          expect(r.styles[i].color, r.ink, reason: 'slot $i');
        }
      });
    }

    Future<TextStyle> renderedTitle(
      WidgetTester tester,
      ThemeData theme,
      Widget bar,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            appBar: PreferredSize(
              preferredSize: const Size.fromHeight(56),
              child: bar,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return DefaultTextStyle.of(
        tester.element(find.text('Page')),
      ).style.merge(tester.widget<Text>(find.text('Page')).style);
    }

    testWidgets('MD3 FushiAppBar（悬浮页头）的页名：收起字号 28、正文色', (
      WidgetTester tester,
    ) async {
      final TextStyle style = await renderedTitle(
        tester,
        _theme(apple: false),
        FushiAppBar(title: const Text('Page')),
      );
      expect(style.fontSize, 28);
      expect(
        style.color,
        fushiMastheadPaletteOf(tester.element(find.text('Page'))).ink,
      );
    });

    testWidgets('Apple 导航栏默认标题（收起后的内联小标题）：17、正文色', (WidgetTester tester) async {
      final TextStyle style = await renderedTitle(
        tester,
        _theme(apple: true),
        const FushiAppleNavBar(title: Text('Page')),
      );
      expect(style.fontSize, 17);
      expect(
        style.color,
        fushiMastheadPaletteOf(tester.element(find.text('Page'))).ink,
      );
    });

    testWidgets('一级切换：标题形态的选中项用页面标题颜色，切换器形态用强调色', (WidgetTester tester) async {
      Future<Color> selectedColor({required bool headline}) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: _theme(apple: false),
            home: Scaffold(
              body: FushiMastheadSwitchHeadline(
                headline: headline,
                child: FushiMastheadSwitch<int>(
                  tabs: const <LibrarySectionTab<int>>[
                    LibrarySectionTab<int>(value: 0, label: 'Mine'),
                    LibrarySectionTab<int>(value: 1, label: 'Online'),
                  ],
                  selected: 0,
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final BuildContext context = tester.element(find.text('Mine'));
        return DefaultTextStyle.of(
          context,
        ).style.merge(tester.widget<Text>(find.text('Mine')).style).color!;
      }

      final Color headlineColor = await selectedColor(headline: true);
      final BuildContext ctx = tester.element(find.text('Mine'));
      expect(headlineColor, fushiMastheadPaletteOf(ctx).ink);
      final Color switcherColor = await selectedColor(headline: false);
      expect(
        switcherColor,
        fushiMastheadPaletteOf(tester.element(find.text('Mine'))).strong,
      );
    });
  });
}
