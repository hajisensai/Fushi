import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/settings/settings_destination_id.dart';
import 'package:fushi/src/settings/settings_kit.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/utils/components/fushi_pill_segmented_button.dart';
import 'package:fushi/src/utils/components/fushi_fill_slot.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_scroll_chrome.dart';
import 'package:fushi/src/utils/settled_theme.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_floating_page_chrome.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show
        FushiAppleScrollEdgeBackdrop,
        FushiAppleSoftScrollEdge,
        kFushiAppleScrollEdgeTail;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/pages/shared/library_section_tabs.dart';
import 'package:fushi/src/utils/components/library_section_tab.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassScrollEdgeEffect, GlassScrollEdgeStyle;

/// 2026-10-09 用户「按钮的悬停 / 按下反馈与可点范围要和可见形状完全一致，全 app
/// 统一，可以选满」：反馈页刷新键、词典管理返回键悬停只亮中间一枚更小的圆 /
/// 方块；书架页签悬停胶囊、选中胶囊、可点区域三者不一致。
///
/// 这里钉住共享组件层的不变式：**可见容器 = ink 区 = 命中区**。
Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

/// Material 下浮动胶囊整体按 [kFushiFloatingCapsuleScale] 缩：56 的圆 / 胶囊在
/// 屏幕上是这个尺寸。
const double _kScaledExtent =
    kFushiFloatingToolbarCompactExtent * kFushiFloatingCapsuleScale;

/// [root] 子树里唯一一个 InkWell 在屏幕上的矩形（走 localToGlobal，含胶囊缩放
/// 变换；`getSize` 只给缩放前的局部尺寸，跨缩放边界比较会失真）。
Rect _inkRect(WidgetTester tester, Finder root) {
  final Finder ink = find.descendant(
    of: root,
    matching: find.byWidgetPredicate((Widget w) => w is InkWell),
  );
  expect(ink, findsOneWidget);
  return tester.getRect(ink);
}

/// [actual] 与 [expected] 在浮点误差内相等（缩放变换后的坐标有 1e-14 级尾差）。
void _expectRect(Rect actual, Rect expected) {
  expect(actual.left, moreOrLessEquals(expected.left));
  expect(actual.top, moreOrLessEquals(expected.top));
  expect(actual.right, moreOrLessEquals(expected.right));
  expect(actual.bottom, moreOrLessEquals(expected.bottom));
}

void _expectSquare(Size actual, double side) {
  expect(actual.width, moreOrLessEquals(side));
  expect(actual.height, moreOrLessEquals(side));
}

/// ink 区与 [root] 在屏幕上重合（撑满整枚圆 / 整颗胶囊）。
void _expectInkFills(WidgetTester tester, Finder root) =>
    _expectRect(_inkRect(tester, root), tester.getRect(root));

/// 在 [root] 中心偏 [offset] 处点一下。
Future<void> _tapAt(WidgetTester tester, Finder root, Offset offset) async {
  await tester.tapAt(tester.getCenter(root) + offset);
  await tester.pump(const Duration(milliseconds: 400));
}

/// 圆边缘内侧的点：原 56 圆里距圆心 25（半径 28 内侧），随胶囊一起缩。
const double _kEdgeInset = 25 * kFushiFloatingCapsuleScale;

void main() {
  setUp(() => LocaleSettings.setLocaleRaw('zh-CN'));
  tearDown(() => LocaleSettings.setLocaleRaw('en'));

  group('圆形页头胶囊（返回 / 单个动作）：ink 与命中区撑满整枚圆', () {
    testWidgets('FushiIconButtonControl', (WidgetTester tester) async {
      int taps = 0;
      await tester.pumpWidget(
        _host(
          FushiPageChromeCircle(
            child: FushiIconButtonControl(
              icon: const Icon(Icons.arrow_back),
              tooltip: 'back',
              onPressed: () => taps++,
            ),
          ),
        ),
      );
      final Finder circle = find.byType(FushiPageChromeCircle);
      _expectSquare(
        tester.getRect(circle).size,
        kFushiPageChromeExtent * kFushiFloatingCapsuleScale,
      );
      _expectInkFills(tester, circle);
      final InkWell ink = tester.widget<InkWell>(
        find.descendant(of: circle, matching: find.byType(InkWell)),
      );
      expect(ink.customBorder, isA<CircleBorder>());
      // 圆的边缘内侧（旧实现 40 的按钮外、56 的圆内；均按胶囊比例缩）也能点中。
      await _tapAt(tester, circle, const Offset(0, _kEdgeInset));
      await _tapAt(tester, circle, const Offset(-_kEdgeInset, 0));
      expect(taps, 2);
    });

    testWidgets('FushiIconButton', (WidgetTester tester) async {
      int taps = 0;
      await tester.pumpWidget(
        _host(
          FushiPageChromeCircle(
            child: FushiIconButton(
              icon: Icons.refresh,
              tooltip: 'refresh',
              onTap: () => taps++,
            ),
          ),
        ),
      );
      final Finder circle = find.byType(FushiPageChromeCircle);
      _expectInkFills(tester, circle);
      final InkWell ink = tester.widget<InkWell>(
        find.descendant(of: circle, matching: find.byType(InkWell)),
      );
      expect(ink.customBorder, isA<CircleBorder>());
      await _tapAt(tester, circle, const Offset(_kEdgeInset, 0));
      expect(taps, 1);
    });

    testWidgets('框架 IconButton（经 IconButtonTheme）', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          FushiPageChromeCircle(
            child: IconButton(icon: const Icon(Icons.close), onPressed: () {}),
          ),
        ),
      );
      final Finder circle = find.byType(FushiPageChromeCircle);
      _expectInkFills(tester, circle);
    });
  });

  testWidgets('页头动作区只有一颗图标按钮时画成圆胶囊（不再是胶囊里一枚小按钮）', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        fushiFloatingHeaderActionGroups(<Widget>[
          FushiIconButton(
            icon: Icons.refresh,
            tooltip: 'refresh',
            onTap: () {},
          ),
        ], (List<Widget> icons) => Row(children: icons)),
      ),
    );
    final Finder circle = find.byType(FushiPageChromeCircle);
    expect(circle, findsOneWidget);
    _expectInkFills(tester, circle);
  });

  testWidgets('FushiFloatingTopBar 返回键：ink = 圆胶囊', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 600,
          child: FushiFloatingTopBar(
            leading: <FushiToolbarItem>[
              FushiToolbarItem(
                icon: Icons.arrow_back,
                label: 'Back',
                onPressed: () {},
              ),
            ],
            title: '词典管理',
          ),
        ),
      ),
    );
    final Finder slot = find.byType(FushiFillSlot);
    expect(slot, findsOneWidget);
    _expectSquare(tester.getRect(slot).size, _kScaledExtent);
    _expectInkFills(tester, slot);
  });

  testWidgets('单按钮悬浮工具栏塌成一枚圆，按钮撑满', (WidgetTester tester) async {
    int taps = 0;
    await tester.pumpWidget(
      _host(
        FushiFloatingToolbar(
          compact: true,
          groups: <List<FushiToolbarItem>>[
            <FushiToolbarItem>[
              FushiToolbarItem(
                icon: Icons.refresh,
                label: 'Refresh',
                onPressed: () => taps++,
              ),
            ],
          ],
        ),
      ),
    );
    final Finder bar = find.byKey(
      const ValueKey<String>('fushi_floating_toolbar'),
    );
    _expectSquare(tester.getRect(bar).size, _kScaledExtent);
    _expectInkFills(tester, bar);
    await _tapAt(tester, bar, const Offset(0, -_kEdgeInset));
    expect(taps, 1);
  });

  testWidgets('浮动分区页签：选中胶囊 = 整格 = ink 区（不再上下各缩 4）', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: LibrarySectionTabs<int>(
              floating: true,
              tabs: const <LibrarySectionTab<int>>[
                LibrarySectionTab<int>(value: 0, label: '书架'),
                LibrarySectionTab<int>(value: 1, label: '来源'),
                LibrarySectionTab<int>(value: 2, label: '设置'),
              ],
              selected: 1,
              onChanged: (int _) {},
              focusIdPrefix: 'hit-area-test',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final TabBar bar = tester.widget<TabBar>(find.byType(TabBar));
    expect(bar.indicatorPadding, EdgeInsets.zero);
    expect(bar.indicatorSize, TabBarIndicatorSize.tab);
    final double barHeight = tester.getSize(find.byType(TabBar)).height;
    final Finder tabInk = find.ancestor(
      of: find.text('来源'),
      matching: find.byType(InkWell),
    );
    expect(
      tabInk.evaluate().any(
        (Element e) => (e.renderObject! as RenderBox).size.height == barHeight,
      ),
      isTrue,
      reason: '页签的 ink 区高度必须等于整条页签（= 选中胶囊高度）',
    );
  });

  group('设置分类图标色调', () {
    test('分类图标不用 red（error 容器不随主题变色，只留给破坏性行）', () {
      for (final SettingsDestinationId id in SettingsDestinationId.values) {
        expect(
          settingsIconToneFor(id),
          isNot(SettingsIconTone.red),
          reason: '$id 用了 red：换主题时只有它还是红的',
        );
      }
    });

    testWidgets('M3E 分类图标统一 primary 实色（不按色调用发虚的 tertiary / secondary）', (
      WidgetTester tester,
    ) async {
      final ColorScheme scheme = ColorScheme.fromSeed(
        seedColor: const Color(0xFF7E57C2),
      );
      late BuildContext captured;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(colorScheme: scheme),
          home: Builder(
            builder: (BuildContext context) {
              captured = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      for (final SettingsDestinationId id in SettingsDestinationId.values) {
        expect(
          settingsToneGlyphColor(captured, settingsIconToneFor(id)),
          scheme.primary,
          reason: '$id 的字形色与宽屏导航行（primary）不一致',
        );
      }
      expect(
        settingsToneGlyphColor(captured, SettingsIconTone.red),
        scheme.error,
        reason: '破坏性行保留 error',
      );
    });
  });

  group('设置滑条拖动跟手', () {
    testWidgets('调用方拖动中不写回 value，滑块仍跟手；松手后交还', (WidgetTester tester) async {
      final List<double> changes = <double>[];
      double? ended;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 500,
                child: AdaptiveSettingsSliderRow(
                  title: '字号',
                  value: 12,
                  min: 12,
                  max: 48,
                  divisions: 36,
                  // 字幕外观滑条的形态：拖动中只预览，不把新值写回 value。
                  onChanged: changes.add,
                  onChangeEnd: (double v) => ended = v,
                ),
              ),
            ),
          ),
        ),
      );
      final Finder slider = find.byType(Slider);
      expect(tester.widget<Slider>(slider).value, 12);
      final TestGesture gesture = await tester.startGesture(
        tester.getTopLeft(slider) + const Offset(30, 24),
      );
      await gesture.moveBy(const Offset(200, 0));
      await tester.pump();
      expect(changes, isNotEmpty);
      expect(
        tester.widget<Slider>(slider).value,
        greaterThan(12),
        reason: '拖动中滑块必须跟手，不能钉在调用方的旧值上',
      );
      await gesture.up();
      await tester.pump();
      expect(ended, isNotNull);
    });
  });

  test('词典弹窗：没有注音的词头不背注音预留（顶栏与词头之间不再空一行）', () {
    final String css = File('assets/popup/popup.css').readAsStringSync();
    // 判据与 #2019 统一：createEntryHeader 只在没有读音时给 .entry-header 挂
    // .no-ruby（不用 :has(rt)——旧 Android WebView 不支持 :has，且按钮位置的 M3E
    // 规则也按同一个 class 调整）。
    final RegExp rule = RegExp(
      r'\.entry-header\.no-ruby \.expression\s*\{[^}]*padding-top:\s*0;',
    );
    expect(rule.hasMatch(css), isTrue);
    // 有注音时预留照旧（BUG-1098 / BUG-2568 的裁切防线）。
    expect(
      RegExp(r'\.expression\s*\{[^}]*padding-top:\s*0\.66em;').hasMatch(css),
      isTrue,
    );
  });

  group('主题过渡：原生窗口只认目标主题', () {
    final ThemeData light = ThemeData(brightness: Brightness.light);
    final ThemeData dark = ThemeData(brightness: Brightness.dark);
    test('fushiSettledTheme 按 themeMode / 平台明暗选目标主题', () {
      ThemeData pick(ThemeMode mode, Brightness platform) => fushiSettledTheme(
        themeMode: mode,
        platformBrightness: platform,
        light: light,
        dark: dark,
      );
      expect(pick(ThemeMode.light, Brightness.dark), same(light));
      expect(pick(ThemeMode.dark, Brightness.light), same(dark));
      expect(pick(ThemeMode.system, Brightness.dark), same(dark));
      expect(pick(ThemeMode.system, Brightness.light), same(light));
    });
  });

  testWidgets('Apple 顶栏 scroll edge：实色档整段栏区实色、只有内沿外是渐隐带', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 300,
              height: 100,
              child: FushiAppleSoftScrollEdge(visible: true, fill: true),
            ),
          ),
        ),
      ),
    );
    final Finder edge = find.byType(FushiAppleScrollEdgeBackdrop);
    expect(edge, findsOneWidget);
    final Rect bar = tester.getRect(edge);
    final Finder fill = find
        .descendant(of: edge, matching: find.byType(ColoredBox))
        .first;
    // 实色区铺满整段栏区，不透明。
    expect(tester.getRect(fill), bar);
    expect(bar.size, const Size(300, 100));
    final Color color = tester.widget<ColoredBox>(fill).color;
    expect(color.a, 1);
    // 渐隐带贴在栏下沿外、与实色区同色，末端全透明。
    final Finder tail = find.descendant(
      of: edge,
      matching: find.byWidgetPredicate(
        (Widget w) =>
            w is DecoratedBox &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).gradient is LinearGradient,
      ),
    );
    expect(
      tester.getRect(tail),
      Rect.fromLTWH(bar.left, bar.bottom, 300, kFushiAppleScrollEdgeTail),
    );
    final LinearGradient gradient =
        (tester.widget<DecoratedBox>(tail).decoration as BoxDecoration)
                .gradient!
            as LinearGradient;
    expect(gradient.colors.first.withValues(alpha: 1), color);
    expect(gradient.colors.last.a, 0);
  });

  testWidgets('Apple 底栏 scroll edge：库的边缘带铺满整盒、只渐隐靠底那一侧', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 300,
              height: 120,
              child: FushiAppleScrollEdge(
                side: FushiScrollEdgeSide.bottom,
                visible: true,
                blur: false,
              ),
            ),
          ),
        ),
      ),
    );
    final Finder band = find.byType(GlassScrollEdgeEffect);
    expect(band, findsOneWidget);
    expect(tester.getSize(band), const Size(300, 120));
    final GlassScrollEdgeEffect effect = tester.widget<GlassScrollEdgeEffect>(
      band,
    );
    expect(effect.style, GlassScrollEdgeStyle.soft);
    expect(effect.fadeBottom, isTrue);
    expect(effect.fadeTop, isFalse);
    expect(effect.bottomFadeHeight, 120);
    expect(effect.fadeColor!.a, 1);
  });

  test('Apple 顶栏把 scroll edge 铺满整段栏区（不再只贴在栏下沿）', () {
    final String src = File(
      'lib/src/utils/components/glass/fushi_glass_bars.dart',
    ).readAsStringSync();
    final int at = src.indexOf('class _AppleBarScrollEdgeState');
    final String body = src.substring(at, src.indexOf('\nclass ', at + 10));
    // 9b97d7975b（所有者 2026-11-24 照 iOS 27 定版）起顶栏 scroll edge 是一整块
    // 模糊压暗底（FushiAppleScrollEdgeBackdrop）：Positioned.fill 铺满栏区，
    // fill 形态的底高取父级给的整段高（从窗口顶到栏下沿），下沿外再一小段渐隐。
    expect(body, contains('Positioned.fill('));
    expect(body, contains('FushiAppleSoftScrollEdge('));
    expect(body, contains('fill: true'));
    final int soft = src.indexOf('class FushiAppleSoftScrollEdge');
    final String softBody = src.substring(
      soft,
      src.indexOf('\nclass ', soft + 10),
    );
    expect(softBody, contains('height: constraints.maxHeight'));
  });

  testWidgets('设置页头（页头大字外壳）：返回 / 动作同高的方形命中区，标题不贴动作', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 600,
          child: SettingsFloatingHeader(
            title: '外观与交互',
            subtitle: '界面',
            onBack: () {},
            actions: <Widget>[
              FushiIconButton(
                icon: Icons.more_vert,
                tooltip: 'more',
                onTap: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 重设计外壳（非墨水屏，PR #3397）的设置页头是页头大字一行
    // （[FushiMastheadHeader]）：返回键与尾部动作是同一尺寸的方形命中区，
    // 页名大字与动作之间留距。旧的三块悬浮胶囊只剩墨水屏。
    final Rect back = tester.getRect(
      find.byTooltip(const DefaultMaterialLocalizations().backButtonTooltip),
    );
    final Rect more = tester.getRect(find.byTooltip('more'));
    expect(back.width, moreOrLessEquals(back.height));
    expect(more.width, moreOrLessEquals(more.height));
    // #3515 起二级页 FushiPageScaffold 默认也走这条页头：返回键保持被取代的
    // AppBar BackButton 的 48×48 命中区（不缩到动作钮的 40），与动作同一行居中。
    expect(
      back.height,
      greaterThanOrEqualTo(kMinInteractiveDimension),
      reason: '返回键命中区不小于 48',
    );
    expect(back.height, greaterThanOrEqualTo(more.height));
    expect(
      back.center.dy,
      moreOrLessEquals(more.center.dy, epsilon: 1),
      reason: '返回键与动作同一行居中',
    );
    final Rect title = tester.getRect(find.text('外观与交互'));
    expect(
      more.left - title.right,
      greaterThanOrEqualTo(4),
      reason: '标题与动作不能贴在一起',
    );
  });

  testWidgets('Material 分段选择器：胶囊轨道 + 选中胶囊，ink = 选中胶囊同形同大', (
    WidgetTester tester,
  ) async {
    int? picked;
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (BuildContext context) => adaptiveSegmentedButton<int>(
            context: context,
            segments: const <ButtonSegment<int>>[
              ButtonSegment<int>(value: 0, icon: Icon(Icons.light_mode)),
              ButtonSegment<int>(value: 1, icon: Icon(Icons.brightness_auto)),
              ButtonSegment<int>(value: 2, icon: Icon(Icons.dark_mode)),
            ],
            selected: const <int>{1},
            onSelectionChanged: (Set<int> v) => picked = v.single,
          ),
        ),
      ),
    );
    expect(find.byType(FushiPillSegmentedButton<int>), findsOneWidget);
    final Finder inks = find.descendant(
      of: find.byType(FushiPillSegmentedButton<int>),
      matching: find.byType(InkWell),
    );
    expect(inks, findsNWidgets(3));
    final Set<Size> sizes = <Size>{
      for (final Element e in inks.evaluate())
        (e.renderObject! as RenderBox).size,
    };
    expect(sizes, hasLength(1), reason: '各段等宽等高');
    expect(sizes.single.height, FushiPillSegmentedButton.segmentHeight);
    for (final Element e in inks.evaluate()) {
      expect((e.widget as InkWell).customBorder, isA<StadiumBorder>());
    }
    await tester.tap(find.byIcon(Icons.dark_mode));
    expect(picked, 2);
  });

  test('设置详情 / 窄屏设置页：页头背后的遮罩实色盖满让位高度', () {
    final String kit = File(
      'lib/src/settings/settings_kit_core.dart',
    ).readAsStringSync();
    expect(kit, contains('solidHeight: inset(),'));
    final String home = File(
      'lib/src/settings/settings_home_page.dart',
    ).readAsStringSync();
    expect(home, contains('solidHeight: _narrowHeaderHeight.value,'));
  });

  test('串流游戏库作为外壳顶层 tab 时让开外壳标题胶囊', () {
    final String src = File(
      'lib/src/pages/implementations/game_stream_library_page.dart',
    ).readAsStringSync();
    expect(src, contains('body: FushiFloatingChromeVisiblePadding('));
  });

  test('分段选中胶囊与轨道对比度 ≥ 3:1（WCAG 非文本），亮 / 暗 × 多种子色', () {
    double lum(Color c) {
      double ch(double v) => v <= 0.03928
          ? v / 12.92
          : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
      return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
    }

    double ratio(Color a, Color b) {
      final double x = lum(a), y = lum(b);
      return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
    }

    for (final Color seed in const <Color>[
      Color(0xFF6750A4),
      Color(0xFF2E7D32),
      Color(0xFFFF9800),
      Color(0xFF00897B),
      Color(0xFFE91E63),
      Color(0xFF616161),
    ]) {
      for (final Brightness b in Brightness.values) {
        final ColorScheme cs = ColorScheme.fromSeed(
          seedColor: seed,
          brightness: b,
        );
        final Color fill = fushiPillSegmentSelectedFill(cs);
        expect(
          ratio(fill, cs.surfaceContainerHigh),
          greaterThanOrEqualTo(3),
          reason: '$seed $b：选中胶囊与轨道',
        );
        expect(
          ratio(fushiPillSegmentSelectedForeground(cs), fill),
          greaterThanOrEqualTo(4.5),
          reason: '$seed $b：选中段文字',
        );
      }
    }
  });
}
