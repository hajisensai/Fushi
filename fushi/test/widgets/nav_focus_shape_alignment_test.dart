import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/utils/adaptive/adaptive_navigation.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/nav_bar_style.dart';
import 'package:fushi/src/utils/adaptive/nav_shape.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart';
import 'package:fushi/src/utils/components/fushi_focus_ring.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show FushiPlainButton;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

const List<AdaptiveNavItem> _items = <AdaptiveNavItem>[
  AdaptiveNavItem(
    icon: Icons.home_outlined,
    selectedIcon: Icons.home,
    label: '首页',
  ),
  AdaptiveNavItem(
    icon: Icons.menu_book_outlined,
    selectedIcon: Icons.menu_book,
    label: '书架',
  ),
  AdaptiveNavItem(
    icon: Icons.movie_outlined,
    selectedIcon: Icons.movie,
    label: '视频',
  ),
  AdaptiveNavItem(
    icon: Icons.tune_outlined,
    selectedIcon: Icons.tune,
    label: '设置',
  ),
];

ThemeData _fushiTheme({ShellRailStyle railStyle = ShellRailStyle.standard}) =>
    buildFushiThemeData(
      scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
      textTheme: Typography.material2021().black,
      glass: FushiGlassMaterial.off,
      shell: FushiShellTheme(railStyle: railStyle),
    );

ThemeData _einkTheme() => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.grey),
  textTheme: Typography.material2021().black,
  eink: true,
  glass: FushiGlassMaterial.off,
);

ThemeData _appleTheme() => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.blue),
  textTheme: Typography.material2021().black,
  glassDesign: true,
  glass: FushiGlassMaterial.off,
).copyWith(platform: TargetPlatform.windows);

/// 定位 [FushiFocusRing] 自己画的那一层边框（无填充、`width: 2`、
/// `strokeAlignOutside`，排除侧栏 0.5px 分隔线与玻璃容器描边）。
Finder _focusRingBox() => find.descendant(
  of: find.byType(FushiFocusRing),
  matching: find.byWidgetPredicate((Widget w) {
    if (w is! DecoratedBox) return false;
    final Decoration d = w.decoration;
    if (d is BoxDecoration && d.color == null && d.border is Border) {
      final BorderSide side = (d.border! as Border).top;
      return side.style == BorderStyle.solid &&
          side.strokeAlign == BorderSide.strokeAlignOutside &&
          side.width == 2.0;
    }
    if (d is ShapeDecoration && d.color == null) {
      final ShapeBorder shape = d.shape;
      return shape is OutlinedBorder &&
          shape.side.style == BorderStyle.solid &&
          shape.side.strokeAlign == BorderSide.strokeAlignOutside &&
          shape.side.width == 2.0;
    }
    return false;
  }),
);

/// 强制进入 traditional 键盘高亮模式，并保证测试结束后还原。
void _useTraditionalFocusHighlight() {
  final FocusManager fm = FocusManager.instance;
  final FocusHighlightStrategy previous = fm.highlightStrategy;
  fm.highlightStrategy = FocusHighlightStrategy.alwaysTraditional;
  addTearDown(() => fm.highlightStrategy = previous);
}

/// 等焦点环的 post-frame 几何计算与 rebuild 落定。
Future<void> _settleRing(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.pump();
  await tester.pump();
}

void _expectRectInflatedBy(
  Rect ring,
  Rect target, {
  double gap = 2,
  String reason = '',
}) {
  expect(ring.left, closeTo(target.left - gap, 0.6), reason: '$reason left');
  expect(ring.top, closeTo(target.top - gap, 0.6), reason: '$reason top');
  expect(ring.right, closeTo(target.right + gap, 0.6), reason: '$reason right');
  expect(
    ring.bottom,
    closeTo(target.bottom + gap, 0.6),
    reason: '$reason bottom',
  );
}

void _expectRingIsMaterialShape(
  WidgetTester tester,
  RoundedPolygon expectedShape, {
  required String reason,
}) {
  final Finder finder = _focusRingBox();
  expect(finder, findsOneWidget, reason: reason);
  final DecoratedBox box = tester.widget<DecoratedBox>(finder);
  expect(
    box.decoration,
    isA<ShapeDecoration>(),
    reason: '$reason：多边形高亮的焦点框不能退化成 BoxDecoration 圆角矩形',
  );
  final ShapeDecoration decoration = box.decoration as ShapeDecoration;
  expect(
    decoration.shape,
    isA<MaterialShapeBorder>(),
    reason: '$reason：焦点框应使用 MaterialShapeBorder',
  );
  final MaterialShapeBorder border = decoration.shape as MaterialShapeBorder;
  expect(border.shape, expectedShape, reason: '$reason：焦点框多边形与 navShapeOf 不一致');
}

void _expectRingIsCapsule(WidgetTester tester, {required String reason}) {
  final Finder finder = _focusRingBox();
  expect(finder, findsOneWidget, reason: reason);
  final Rect ringRect = tester.getRect(finder);
  final DecoratedBox box = tester.widget<DecoratedBox>(finder);
  final double cap = ringRect.shortestSide / 2;
  final Decoration d = box.decoration;
  if (d is BoxDecoration) {
    final BorderRadius r = (d.borderRadius! as BorderRadius);
    expect(r.topLeft.x, closeTo(cap, 0.6), reason: '$reason：焦点框应是胶囊圆角');
    expect(r.bottomRight.x, closeTo(cap, 0.6), reason: '$reason：焦点框应是胶囊圆角');
  } else if (d is ShapeDecoration) {
    expect(d.shape, isA<StadiumBorder>(), reason: reason);
  } else {
    fail('$reason：未知装饰类型 $d');
  }
}

void _expectRingIsSuperellipse(
  WidgetTester tester, {
  required double expectedRadius,
  required String reason,
}) {
  final Finder finder = _focusRingBox();
  expect(finder, findsOneWidget, reason: reason);
  final DecoratedBox box = tester.widget<DecoratedBox>(finder);
  expect(
    box.decoration,
    isA<ShapeDecoration>(),
    reason: '$reason：Apple 超椭圆按钮的焦点框应保留 RoundedSuperellipseBorder',
  );
  final ShapeDecoration decoration = box.decoration as ShapeDecoration;
  expect(decoration.shape, isA<RoundedSuperellipseBorder>(), reason: reason);
  final RoundedSuperellipseBorder border =
      decoration.shape as RoundedSuperellipseBorder;
  final BorderRadius r = border.borderRadius.resolve(TextDirection.ltr);
  expect(
    r.topLeft.x,
    closeTo(expectedRadius, 0.6),
    reason: '$reason：超椭圆圆角应与高亮外扩 gap 对齐',
  );
}

Rect _inkLayerRect(WidgetTester tester, InkWell inkWell, Finder inkFinder) {
  final RenderBox ref = tester.renderObject<RenderBox>(inkFinder);
  final RectCallback? callback = inkWell.getRectCallback(ref);
  final Rect local = callback == null ? Offset.zero & ref.size : callback();
  return MatrixUtils.transformRect(ref.getTransformTo(null), local);
}

Future<void> _pumpRail(
  WidgetTester tester, {
  required ThemeData theme,
  required bool extended,
  int currentIndex = 0,
  bool focusNavEnabled = true,
  VoidCallback? onToggleExtended,
}) async {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: FushiGlassScope(
        child: FushiFocusRoot(
          enabled: focusNavEnabled,
          child: FushiFocusRing(
            enabled: focusNavEnabled,
            child: Scaffold(
              body: Row(
                children: <Widget>[
                  Builder(
                    builder: (BuildContext context) => adaptiveNavRail(
                      context: context,
                      currentIndex: currentIndex,
                      onTap: (_) {},
                      items: _items,
                      extended: extended,
                      onToggleExtended: onToggleExtended,
                    ),
                  ),
                  const Expanded(child: SizedBox.expand()),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await _settleRing(tester);
}

Future<void> _pumpBottomBar(
  WidgetTester tester, {
  required ThemeData theme,
  required AdaptiveNavBarStyle barStyle,
  int currentIndex = 0,
  bool showLabels = false,
  bool minimized = false,
  int? glassSearchIndex,
  bool focusNavEnabled = true,
}) async {
  tester.view.physicalSize = const Size(420, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: FushiGlassScope(
        child: FushiFocusRoot(
          enabled: focusNavEnabled,
          child: FushiFocusRing(
            enabled: focusNavEnabled,
            child: Scaffold(
              extendBody: true,
              body: const SizedBox.expand(),
              bottomNavigationBar: Builder(
                builder: (BuildContext context) => adaptiveBottomBar(
                  context: context,
                  currentIndex: currentIndex,
                  onTap: (_) {},
                  items: _items,
                  showLabels: showLabels,
                  glassMinimized: minimized,
                  glassSearchIndex: glassSearchIndex,
                  barStyle: barStyle,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await _settleRing(tester);
}

void main() {
  setUp(_useTraditionalFocusHighlight);

  group('桌面收起侧栏：焦点框与 InkWell 都使用 navShapeOf 多边形', () {
    final List<(String, ThemeData)> cases = <(String, ThemeData)>[
      ('Fushi standard', _fushiTheme(railStyle: ShellRailStyle.standard)),
      ('Fushi notch', _fushiTheme(railStyle: ShellRailStyle.notch)),
      ('Fushi spine', _fushiTheme(railStyle: ShellRailStyle.spine)),
      ('E-ink', _einkTheme()),
    ];

    for (final (String name, ThemeData theme) in cases) {
      testWidgets('$name：选中项与未选中项焦点框都与 NavMorphShape 同形同框', (
        WidgetTester tester,
      ) async {
        await _pumpRail(tester, theme: theme, extended: false, currentIndex: 0);
        final FushiFocusController controller = FushiFocusRoot.controllerOf(
          tester.element(find.byKey(fushiMaterialNavKey)),
        );

        // 选中项（0）：焦点框 = navShapeOf(_items, 0)，外扩 2px。
        expect(
          controller.requestById(const FushiFocusId('nav-rail-0')),
          isTrue,
        );
        await _settleRing(tester);
        final Rect selectedShapeRect = tester.getRect(
          find.byWidgetPredicate((Widget w) => w is NavMorphShape && w.visible),
        );
        _expectRingIsMaterialShape(
          tester,
          navShapeOf(_items, 0),
          reason: '$name 收起侧栏选中项',
        );
        _expectRectInflatedBy(
          tester.getRect(_focusRingBox()),
          selectedShapeRect,
          reason: '$name 收起侧栏选中项',
        );

        // 未选中项（1）：无可见 NavMorphShape 时焦点框仍须使用 navShapeOf(_items, 1)。
        expect(
          controller.requestById(const FushiFocusId('nav-rail-1')),
          isTrue,
        );
        await _settleRing(tester);
        final Finder unselectedSlot = find
            .ancestor(
              of: find.byIcon(_items[1].icon),
              matching: find.byWidgetPredicate(
                (Widget w) => w is SizedBox && w.key is GlobalKey,
              ),
            )
            .first;
        _expectRingIsMaterialShape(
          tester,
          navShapeOf(_items, 1),
          reason: '$name 收起侧栏未选中项',
        );
        _expectRectInflatedBy(
          tester.getRect(_focusRingBox()),
          tester.getRect(unselectedSlot),
          reason: '$name 收起侧栏未选中项',
        );

        // InkWell 悬停 / 焦点叠加层也使用同一个 MaterialShapeBorder。
        final Finder inkFinder = find
            .ancestor(
              of: find.byIcon(_items[1].icon),
              matching: find.byWidgetPredicate((Widget w) => w is InkWell),
            )
            .first;
        final InkWell inkWell = tester.widget<InkWell>(inkFinder);
        expect(
          inkWell.customBorder,
          MaterialShapeBorder(shape: navShapeOf(_items, 1)),
          reason: '$name 收起侧栏 InkWell customBorder',
        );
        expect(
          _inkLayerRect(tester, inkWell, inkFinder),
          rectMoreOrLessEquals(tester.getRect(unselectedSlot), epsilon: 0.1),
          reason: '$name 收起侧栏 InkWell 矩形应与形状槽一致',
        );
      });
    }
  });

  group('桌面展开侧栏：焦点框与 InkWell 与选中高亮对齐', () {
    for (final (String name, ThemeData theme) in <(String, ThemeData)>[
      ('Fushi standard', _fushiTheme(railStyle: ShellRailStyle.standard)),
      ('E-ink', _einkTheme()),
    ]) {
      testWidgets('$name：焦点框和 InkWell 都贴合整行胶囊', (WidgetTester tester) async {
        await _pumpRail(tester, theme: theme, extended: true, currentIndex: 0);
        final FushiFocusController controller = FushiFocusRoot.controllerOf(
          tester.element(find.byKey(fushiMaterialNavKey)),
        );
        expect(
          controller.requestById(const FushiFocusId('nav-rail-1')),
          isTrue,
        );
        await _settleRing(tester);

        final Finder rowFinder = find
            .ancestor(
              of: find.text(_items[1].label),
              matching: find.byType(AnimatedContainer),
            )
            .first;
        final Rect rowRect = tester.getRect(rowFinder);
        _expectRingIsCapsule(tester, reason: '$name 展开侧栏');
        _expectRectInflatedBy(
          tester.getRect(_focusRingBox()),
          rowRect,
          reason: '$name 展开侧栏',
        );

        final Finder inkFinder = find
            .ancestor(
              of: find.text(_items[1].label),
              matching: find.byWidgetPredicate((Widget w) => w is InkWell),
            )
            .first;
        final InkWell inkWell = tester.widget<InkWell>(inkFinder);
        expect(
          inkWell.customBorder,
          isA<StadiumBorder>(),
          reason: '$name 展开侧栏 InkWell 应是整行胶囊',
        );
        expect(
          _inkLayerRect(tester, inkWell, inkFinder),
          rectMoreOrLessEquals(rowRect, epsilon: 0.1),
          reason: '$name 展开侧栏 InkWell 左右边界应与整行胶囊一致',
        );
      });
    }

    for (final ShellRailStyle style in <ShellRailStyle>[
      ShellRailStyle.notch,
      ShellRailStyle.spine,
    ]) {
      testWidgets(
        'Fushi ${style.name}：InkWell 在图标槽用 navShapeOf 多边形，焦点框贴合整行胶囊',
        (WidgetTester tester) async {
          await _pumpRail(
            tester,
            theme: _fushiTheme(railStyle: style),
            extended: true,
            currentIndex: 0,
          );
          final FushiFocusController controller = FushiFocusRoot.controllerOf(
            tester.element(find.byKey(fushiMaterialNavKey)),
          );
          expect(
            controller.requestById(const FushiFocusId('nav-rail-1')),
            isTrue,
          );
          await _settleRing(tester);

          final Finder rowFinder = find
              .ancestor(
                of: find.text(_items[1].label),
                matching: find.byType(AnimatedContainer),
              )
              .first;
          _expectRingIsCapsule(tester, reason: 'Fushi ${style.name} 展开侧栏');
          _expectRectInflatedBy(
            tester.getRect(_focusRingBox()),
            tester.getRect(rowFinder),
            reason: 'Fushi ${style.name} 展开侧栏',
          );

          final Finder glyphSlot = find
              .ancestor(
                of: find.byIcon(_items[1].icon),
                matching: find.byWidgetPredicate(
                  (Widget w) =>
                      w is SizedBox && w.width == 40 && w.height == 40,
                ),
              )
              .first;
          final Finder inkFinder = find
              .ancestor(
                of: find.text(_items[1].label),
                matching: find.byWidgetPredicate((Widget w) => w is InkWell),
              )
              .first;
          final InkWell inkWell = tester.widget<InkWell>(inkFinder);
          expect(
            inkWell.customBorder,
            MaterialShapeBorder(shape: navShapeOf(_items, 1)),
            reason: 'Fushi ${style.name} 展开侧栏 InkWell 应是图标槽多边形',
          );
          expect(
            _inkLayerRect(tester, inkWell, inkFinder),
            rectMoreOrLessEquals(tester.getRect(glyphSlot), epsilon: 0.1),
          );
        },
      );
    }

    testWidgets('MD3 侧栏菜单钮：焦点框是胶囊而非圆角 10 的方框', (WidgetTester tester) async {
      await _pumpRail(
        tester,
        theme: _fushiTheme(),
        extended: true,
        onToggleExtended: () {},
      );
      final FushiFocusController controller = FushiFocusRoot.controllerOf(
        tester.element(find.byKey(fushiMaterialNavKey)),
      );
      expect(
        controller.requestById(const FushiFocusId('nav-rail-menu')),
        isTrue,
      );
      await _settleRing(tester);
      final Finder menuInk = find
          .ancestor(
            of: find.byIcon(FushiIcons.menuOpen),
            matching: find.byWidgetPredicate((Widget w) => w is InkWell),
          )
          .first;
      _expectRingIsCapsule(tester, reason: '侧栏菜单钮');
      _expectRectInflatedBy(
        tester.getRect(_focusRingBox()),
        tester.getRect(menuInk),
        reason: '侧栏菜单钮',
      );
    });
  });

  group('Apple 导航：焦点框保持超椭圆 / 胶囊 / 圆形外形', () {
    testWidgets('Apple 宽窗侧栏：焦点框是 RoundedSuperellipseBorder 且贴合高亮行', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final GlobalKey rootKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: _appleTheme(),
          home: FushiGlassScope(
            child: FushiFocusRoot(
              child: FushiFocusRing(
                child: AppleSidebarTabsShell(
                  key: rootKey,
                  items: _items,
                  currentIndex: 0,
                  onTap: (_) {},
                  sections: const <AppleSidebarSection>[
                    AppleSidebarSection(indices: <int>[0, 1, 2]),
                  ],
                  footer: const <int>[3],
                  tabBar: false,
                  onToggle: () {},
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      await _settleRing(tester);
      final FushiFocusController controller = FushiFocusRoot.controllerOf(
        rootKey.currentContext!,
      );
      expect(controller.requestById(const FushiFocusId('nav-rail-0')), isTrue);
      await _settleRing(tester);

      final Finder rowBtn = find
          .ancestor(
            of: find.text(_items[0].label),
            matching: find.byType(FushiPlainButton),
          )
          .first;
      final FushiPlainButton button = tester.widget<FushiPlainButton>(rowBtn);
      _expectRingIsSuperellipse(
        tester,
        expectedRadius: button.borderRadius.topLeft.x + 2,
        reason: 'Apple 宽窗侧栏选中行',
      );
      _expectRectInflatedBy(
        tester.getRect(_focusRingBox()),
        tester.getRect(rowBtn),
        reason: 'Apple 宽窗侧栏选中行',
      );
    });

    testWidgets('Apple 宽窗顶部标签栏：焦点框是胶囊而非圆角 10 方框', (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final GlobalKey rootKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: _appleTheme(),
          home: FushiGlassScope(
            child: FushiFocusRoot(
              child: FushiFocusRing(
                child: AppleSidebarTabsShell(
                  key: rootKey,
                  items: _items,
                  currentIndex: 0,
                  onTap: (_) {},
                  sections: const <AppleSidebarSection>[
                    AppleSidebarSection(indices: <int>[0, 1, 2]),
                  ],
                  footer: const <int>[3],
                  tabBar: true,
                  onToggle: () {},
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
        ),
      );
      await _settleRing(tester);
      final FushiFocusController controller = FushiFocusRoot.controllerOf(
        rootKey.currentContext!,
      );
      expect(controller.requestById(const FushiFocusId('nav-rail-1')), isTrue);
      await _settleRing(tester);

      _expectRingIsCapsule(tester, reason: 'Apple 宽窗顶部标签栏');
    });

    testWidgets('Apple 窄侧栏：焦点框是 RoundedSuperellipseBorder 且贴合按钮', (
      WidgetTester tester,
    ) async {
      await _pumpRail(tester, theme: _appleTheme(), extended: false);
      final FushiFocusController controller = FushiFocusRoot.controllerOf(
        tester.element(find.byKey(fushiMaterialNavKey)),
      );
      expect(controller.requestById(const FushiFocusId('nav-rail-0')), isTrue);
      await _settleRing(tester);

      final Finder rowBtn = find
          .ancestor(
            of: find.text(_items[0].label),
            matching: find.byType(FushiPlainButton),
          )
          .first;
      final FushiPlainButton button = tester.widget<FushiPlainButton>(rowBtn);
      _expectRingIsSuperellipse(
        tester,
        expectedRadius: button.borderRadius.topLeft.x + 2,
        reason: 'Apple 窄侧栏',
      );
      _expectRectInflatedBy(
        tester.getRect(_focusRingBox()),
        tester.getRect(rowBtn),
        reason: 'Apple 窄侧栏',
      );
    });

    testWidgets('Apple 底栏 modeStrip 与搜索圆钮：焦点框都是圆形/胶囊而非圆角 10', (
      WidgetTester tester,
    ) async {
      await _pumpBottomBar(
        tester,
        theme: _appleTheme(),
        barStyle: AdaptiveNavBarStyle.modeStrip,
        glassSearchIndex: 3,
      );
      final FushiFocusController controller = FushiFocusRoot.controllerOf(
        tester.element(find.byKey(fushiMaterialNavKey)),
      );
      expect(controller.requestById(const FushiFocusId('nav-bar-1')), isTrue);
      await _settleRing(tester);
      _expectRingIsCapsule(tester, reason: 'Apple modeStrip 目的地格');

      expect(controller.requestById(const FushiFocusId('nav-bar-3')), isTrue);
      await _settleRing(tester);
      _expectRingIsCapsule(tester, reason: 'Apple 底栏搜索圆钮');
    });
  });

  group('MD3 与墨水屏底栏（平铺 / modeStrip / dial / FAB）：焦点框与高亮同形', () {
    for (final (String name, ThemeData theme) in <(String, ThemeData)>[
      ('Fushi', _fushiTheme()),
      ('E-ink', _einkTheme()),
    ]) {
      testWidgets('$name modeStrip（出厂默认）：焦点框是 navShapeOf 多边形', (
        WidgetTester tester,
      ) async {
        await _pumpBottomBar(
          tester,
          theme: theme,
          barStyle: AdaptiveNavBarStyle.modeStrip,
          currentIndex: 0,
          showLabels: false,
        );
        final FushiFocusController controller = FushiFocusRoot.controllerOf(
          tester.element(find.byKey(fushiMaterialNavKey)),
        );
        expect(controller.requestById(const FushiFocusId('nav-bar-1')), isTrue);
        await _settleRing(tester);
        _expectRingIsMaterialShape(
          tester,
          navShapeOf(_items, 1),
          reason: '$name modeStrip 底栏项',
        );
      });

      testWidgets('$name 平铺纯图标底栏：焦点框与 InkWell 都是 navShapeOf 多边形', (
        WidgetTester tester,
      ) async {
        await _pumpBottomBar(
          tester,
          theme: theme,
          barStyle: AdaptiveNavBarStyle.flat,
          currentIndex: 0,
          showLabels: false,
          glassSearchIndex: 3,
        );
        final FushiFocusController controller = FushiFocusRoot.controllerOf(
          tester.element(find.byKey(fushiMaterialNavKey)),
        );
        expect(controller.requestById(const FushiFocusId('nav-bar-1')), isTrue);
        await _settleRing(tester);
        _expectRingIsMaterialShape(
          tester,
          navShapeOf(_items, 1),
          reason: '$name 平铺纯图标底栏项',
        );
        final Finder inkFinder = find
            .ancestor(
              of: find.byIcon(_items[1].icon),
              matching: find.byWidgetPredicate((Widget w) => w is InkWell),
            )
            .first;
        expect(
          tester.widget<InkWell>(inkFinder).customBorder,
          MaterialShapeBorder(shape: navShapeOf(_items, 1)),
          reason: '$name 平铺纯图标底栏 InkWell',
        );

        // 底栏 FAB：圆角 20+2，不再退化成 8+2。
        expect(
          controller.requestById(const FushiFocusId('nav-bar-fab')),
          isTrue,
        );
        await _settleRing(tester);
        final DecoratedBox fabRing = tester.widget<DecoratedBox>(
          _focusRingBox(),
        );
        final BorderRadius r =
            (fabRing.decoration as BoxDecoration).borderRadius! as BorderRadius;
        expect(r.topLeft.x, closeTo(22, 0.6), reason: '$name 底栏 FAB 焦点框圆角');
      });

      testWidgets('$name dial 旋钮：焦点框是圆形', (WidgetTester tester) async {
        await _pumpBottomBar(
          tester,
          theme: theme,
          barStyle: AdaptiveNavBarStyle.dial,
          currentIndex: 0,
          showLabels: false,
        );
        final FushiFocusController controller = FushiFocusRoot.controllerOf(
          tester.element(find.byKey(fushiMaterialNavKey)),
        );
        expect(
          controller.requestById(const FushiFocusId('nav-bar-dial')),
          isTrue,
        );
        await _settleRing(tester);
        _expectRingIsCapsule(tester, reason: '$name dial 旋钮');
      });

      testWidgets('$name 最小化小胶囊：焦点框是胶囊', (WidgetTester tester) async {
        await _pumpBottomBar(
          tester,
          theme: theme,
          barStyle: AdaptiveNavBarStyle.flat,
          currentIndex: 0,
          minimized: true,
        );
        final FushiFocusController controller = FushiFocusRoot.controllerOf(
          tester.element(find.byKey(fushiMaterialNavKey)),
        );
        expect(
          controller.requestById(const FushiFocusId('nav-mini-bar')),
          isTrue,
        );
        await _settleRing(tester);
        _expectRingIsCapsule(tester, reason: '$name 最小化小胶囊');
      });
    }
  });
}
