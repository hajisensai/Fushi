// 页面大标题样式三项（拍板台 DN2p82rNPg：字号比例 / 粗细 / 颜色）的生效链：
// 偏好 → ThemeNotifier → [FushiShellTheme.pageTitle] → MD3 页头大字
// （fushiMastheadTitleStyle / FushiPageTitleMetrics.titleScaleOf）与 Apple 大标题
// （fushiAppleNavTitleStyle、页头几何的收起比例）。设置页 harness 里没有外壳页头，
// effect 由本文件咬住（settings_schema_coverage 的 kCoveredElsewhere 指到这里）。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart'
    show kFushiPrefRegistry;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial;
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart'
    show buildFushiThemeData;
import 'package:fushi/src/utils/adaptive/shell_style.dart';
import 'package:fushi/src/utils/components/fushi_page_masthead.dart';
import 'package:fushi/src/settings/settings_kit_core.dart'
    show SettingsKitStyle;
import 'package:fushi/src/utils/components/fushi_floating_page_chrome.dart'
    show FushiPageChromeTitle;
import 'package:fushi/src/utils/components/fushi_page_title_metrics.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiAppBar, FushiAppleNavBar;
import 'package:fushi/src/utils/components/library_section_tab.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/theme_fixture.dart';

ThemeData _theme({
  required bool apple,
  FushiPageTitleStyle pageTitle = const FushiPageTitleStyle(),
}) => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
  textTheme: Typography.material2021().black,
  glass: FushiGlassMaterial.off,
  glassDesign: apple,
  shell: FushiShellTheme(pageTitle: pageTitle),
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
  group('偏好 → 主题扩展', () {
    late FushiDatabase database;
    late ThemeNotifier notifier;

    setUp(() {
      database = FushiDatabase.forTesting(NativeDatabase.memory());
      notifier = ThemeNotifier(database, () => const TextTheme())
        ..loadFromPrefsSnapshot(<String, String>{
          'design_system': PrefCodec.encode('material'),
          'brightness_mode': PrefCodec.encode('light'),
        });
    });

    tearDown(() async {
      notifier.dispose();
      await database.close();
    });

    FushiPageTitleStyle titleOfTheme() =>
        notifier.theme.extension<FushiShellTheme>()!.pageTitle;

    test('出厂：比例 1、粗细没选过、正文色', () {
      expect(titleOfTheme(), const FushiPageTitleStyle());
      expect(titleOfTheme().weight, isNull);
      expect(titleOfTheme().color, PageTitleColor.body);
    });

    test('三项改了主题扩展跟着变，字号越界夹到范围内', () async {
      await notifier.setPageTitleFontScale(0.8);
      await notifier.setPageTitleWeight(PageTitleWeight.regular);
      await notifier.setPageTitleColor(PageTitleColor.accent);
      expect(
        titleOfTheme(),
        const FushiPageTitleStyle(
          fontScale: 0.8,
          weight: PageTitleWeight.regular,
          color: PageTitleColor.accent,
        ),
      );

      await notifier.setPageTitleFontScale(5);
      expect(titleOfTheme().fontScale, FushiPageTitleStyle.maxFontScale);
      await notifier.setPageTitleFontScale(0.1);
      expect(titleOfTheme().fontScale, FushiPageTitleStyle.minFontScale);
    });

    test('粗细清掉回到没选过（跟出厂字重走）', () async {
      await notifier.setPageTitleWeight(PageTitleWeight.bold);
      expect(notifier.hasStoredPageTitleWeight, isTrue);
      await notifier.setPageTitleWeight(null);
      expect(notifier.pageTitleWeight, isNull);
      expect(titleOfTheme().weight, isNull);
    });

    test('三个偏好键登记成随 Profile 的类型化设置键，不进作品级主题名单', () {
      for (final String key in <String>[
        ThemeNotifier.pageTitleFontScalePrefKey,
        ThemeNotifier.pageTitleWeightPrefKey,
        ThemeNotifier.pageTitleColorPrefKey,
      ]) {
        expect(kFushiPrefRegistry.keyNamed(key), isNotNull, reason: key);
        expect(
          kFushiPrefRegistry.has(key, PrefTrait.outsideProfile),
          isFalse,
          reason: key,
        );
        expect(ThemeNotifier.isProfileThemePrefKey(key), isFalse, reason: key);
      }
    });
  });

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

    testWidgets('比例 / 粗细 / 强调色：展开与收起一起缩，收缩比例不变', (WidgetTester tester) async {
      final ThemeData theme = _theme(
        apple: false,
        pageTitle: const FushiPageTitleStyle(
          fontScale: 0.7,
          weight: PageTitleWeight.bold,
          color: PageTitleColor.accent,
        ),
      );
      final ({
        TextStyle page,
        TextStyle section,
        FushiPageTitleScale scale,
        Color strong,
      })
      r = await _read(
        tester,
        theme,
        (BuildContext context) => (
          page: fushiMastheadTitleStyle(context, compact: true),
          section: fushiMastheadTitleStyle(
            context,
            compact: true,
            tier: FushiPageTitleTier.section,
          ),
          scale: FushiPageTitleMetrics.titleScaleOf(context, compact: true),
          strong: fushiMastheadPaletteOf(context).strong,
        ),
      );
      expect(r.page.fontSize, closeTo(34 * 0.7, 1e-9));
      expect(r.page.fontWeight, FontWeight.w700);
      expect(r.page.color, r.strong);
      expect(r.section.fontSize, closeTo(26 * 0.7, 1e-9));
      expect(r.scale.collapsedFontSize, closeTo(24 * 0.7, 1e-9));
      expect(
        r.scale.collapsedFontSize / r.scale.fontSize,
        closeTo(24 / 34, 1e-9),
      );
    });

    testWidgets('没选粗细时各档保留自己的出厂字重（设置分类页 w700）', (WidgetTester tester) async {
      final ThemeData theme = _theme(
        apple: false,
        pageTitle: const FushiPageTitleStyle(fontScale: 0.8),
      );
      final TextStyle section = await _read(
        tester,
        theme,
        (BuildContext context) => fushiMastheadTitleStyle(
          context,
          compact: true,
          tier: FushiPageTitleTier.section,
        ),
      );
      expect(section.fontWeight, FontWeight.w700);
    });
  });

  group('Apple 大标题', () {
    testWidgets('出厂 34 / w700 / label 色；调过后跟着变', (WidgetTester tester) async {
      final TextStyle stock = await _read(
        tester,
        _theme(apple: true),
        (BuildContext context) =>
            fushiAppleNavTitleStyle(context, compact: true),
      );
      expect(stock.fontSize, 34);
      expect(stock.fontWeight, FontWeight.w700);

      final ({TextStyle style, Color strong}) r = await _read(
        tester,
        _theme(
          apple: true,
          pageTitle: const FushiPageTitleStyle(
            fontScale: 0.75,
            weight: PageTitleWeight.heavy,
            color: PageTitleColor.accent,
          ),
        ),
        (BuildContext context) => (
          style: fushiAppleNavTitleStyle(context, compact: true),
          strong: fushiMastheadPaletteOf(context).strong,
        ),
      );
      expect(r.style.fontSize, closeTo(34 * 0.75, 1e-9));
      expect(r.style.fontWeight, FontWeight.w900);
      expect(r.style.color, r.strong);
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
    const FushiPageTitleStyle tuned = FushiPageTitleStyle(
      fontScale: 0.6,
      weight: PageTitleWeight.regular,
      color: PageTitleColor.accent,
    );

    testWidgets('出厂不变：MD3 页头胶囊 titleLarge w700 正文色', (
      WidgetTester tester,
    ) async {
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
      testWidgets('${apple ? 'Apple' : 'MD3'}：页头胶囊 / 设置页头两档跟着比例、粗细、颜色走', (
        WidgetTester tester,
      ) async {
        final SettingsKitStyle kit = apple
            ? SettingsKitStyle.apple
            : SettingsKitStyle.expressive;
        final ({List<TextStyle> stock, List<TextStyle> styled, Color strong})
        r = await _read(tester, _theme(apple: apple, pageTitle: tuned), (
          BuildContext context,
        ) {
          final (TextStyle expanded, TextStyle collapsed, TextStyle _) = kit
              .headerTextStyles(context);
          // 出厂字号 = 各出口的出厂字阶（主题 textTheme 对应档）。
          final TextTheme text = Theme.of(context).textTheme;
          final List<TextStyle> stock = <TextStyle>[
            (apple ? text.headlineLarge : text.headlineSmall)!,
            (apple ? text.titleLarge : text.titleMedium)!,
            text.titleLarge!,
          ];
          return (
            stock: stock,
            styled: <TextStyle>[
              expanded,
              collapsed,
              FushiPageChromeTitle.titleStyleOf(context),
            ],
            strong: fushiMastheadPaletteOf(context).strong,
          );
        });
        for (int i = 0; i < r.styled.length; i++) {
          expect(
            r.styled[i].fontSize,
            closeTo(r.stock[i].fontSize! * 0.6, 1e-9),
            reason: 'slot $i',
          );
          expect(r.styled[i].fontWeight, FontWeight.w400, reason: 'slot $i');
          expect(r.styled[i].color, r.strong, reason: 'slot $i');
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

    testWidgets('MD3 FushiAppBar（悬浮页头）的页名跟着走：收起字号 28 × 比例', (
      WidgetTester tester,
    ) async {
      final TextStyle style = await renderedTitle(
        tester,
        _theme(apple: false, pageTitle: tuned),
        FushiAppBar(title: const Text('Page')),
      );
      expect(style.fontSize, closeTo(28 * 0.6, 1e-9));
      expect(style.fontWeight, FontWeight.w400);
    });

    testWidgets('Apple 导航栏默认标题（收起后的内联小标题）跟着走', (WidgetTester tester) async {
      final TextStyle style = await renderedTitle(
        tester,
        _theme(apple: true, pageTitle: tuned),
        const FushiAppleNavBar(title: Text('Page')),
      );
      expect(style.fontSize, closeTo(17 * 0.6, 1e-9));
      expect(style.fontWeight, FontWeight.w400);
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

  test('主题过渡：字号比例连续插值，粗细 / 颜色过半切换', () {
    final ThemeData a = _theme(apple: false);
    final ThemeData b = _theme(
      apple: false,
      pageTitle: const FushiPageTitleStyle(
        fontScale: 0.6,
        weight: PageTitleWeight.regular,
        color: PageTitleColor.accent,
      ),
    );
    final FushiPageTitleStyle mid = ThemeData.lerp(
      a,
      b,
      0.25,
    ).extension<FushiShellTheme>()!.pageTitle;
    expect(mid.fontScale, closeTo(0.9, 1e-9));
    expect(mid.weight, isNull);
    expect(mid.color, PageTitleColor.body);
  });
}
