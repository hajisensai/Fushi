import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

// 列表与容器包装契约：MD3 下是原 ListTile / ExpansionTile / Divider / Card /
// Badge；玻璃下按 Apple 26 内容层规则是实色——列表行是 [FushiAppleRow]、
// 卡片是 [FushiAppleGroupSurface]（secondaryGroupedBackground）、分隔线是
// separator 细线、Badge 是 systemRed 实色徽标，都不是玻璃组件。列表行可 Tab
// 聚焦、Enter 激活，选中态有可见高亮。
//
// 列表行 / 折叠行属于内容层（`usesAppleContentLayer`，2026-12-15 用户）：Fushi 设计
// （非玻璃、非墨水屏）也是 Apple 实色行，原 ListTile / ExpansionTile 只剩墨水屏。

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  required bool glass,
  bool eink = false,
}) async {
  final ThemeData theme = buildFushiThemeData(
    scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
    textTheme: Typography.material2021().black,
    glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
    glassDesign: glass,
    eink: eink,
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: FushiGlassScope(
        child: Scaffold(body: ListView(children: <Widget>[child])),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('focusable: false 的可点行不留焦点节点，点按照常', (WidgetTester tester) async {
    int taps = 0;
    late FocusNode seen;
    final FocusNode outer = FocusNode();
    addTearDown(outer.dispose);
    await _pump(
      tester,
      Focus(
        focusNode: outer,
        child: FushiAppleRow(
          focusable: false,
          onTap: () => taps++,
          child: Builder(
            builder: (BuildContext context) {
              seen = Focus.of(context);
              return const Text('row');
            },
          ),
        ),
      ),
      glass: true,
    );
    expect(seen, same(outer));
    await tester.tap(find.text('row'));
    expect(taps, 1);
  });

  // BUG-6917：不透明的高亮渐变到「透明的黑」，半路会比高亮本身更暗。
  testWidgets('松手淡出途中不比按下时更暗', (WidgetTester tester) async {
    await _pump(
      tester,
      FushiAppleRow(onTap: () {}, child: const Text('row')),
      glass: false,
    );
    Color shown() {
      final BoxDecoration fill =
          tester
                  .widget<DecoratedBox>(
                    find
                        .descendant(
                          of: find.byType(AnimatedContainer),
                          matching: find.byWidgetPredicate(
                            (Widget w) =>
                                w is DecoratedBox &&
                                w.position == DecorationPosition.background,
                          ),
                        )
                        .first,
                  )
                  .decoration
              as BoxDecoration;
      return Color.alphaBlend(fill.color!, Colors.white);
    }

    final TestGesture finger = await tester.startGesture(
      tester.getCenter(find.text('row')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final double pressed = shown().computeLuminance();
    expect(pressed, lessThan(1));
    await finger.up();
    await tester.pump();
    for (int i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(shown().computeLuminance(), greaterThanOrEqualTo(pressed - 1e-3));
    }
  });

  group('FushiListTileControl', () {
    testWidgets('e-ink builds the original ListTile', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        FushiListTileControl(title: const Text('row'), onTap: () {}),
        glass: false,
        eink: true,
      );
      expect(find.byType(ListTile), findsOneWidget);
      expect(find.byType(FushiAppleRow), findsNothing);
      expect(find.byType(GlassListTile), findsNothing);
    });

    testWidgets('Fushi design (non-glass) renders the Apple row', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        FushiListTileControl(title: const Text('row'), onTap: () {}),
        glass: false,
      );
      expect(find.byType(FushiAppleRow), findsOneWidget);
      expect(find.byType(ListTile), findsNothing);
      // 排版是库行，底是实色：没有玻璃渲染层。
      expect(find.byType(GlassListTile), findsOneWidget);
      expect(find.byType(AdaptiveGlass), findsNothing);
    });

    testWidgets('glass renders a solid Apple row with all slots', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        FushiListTileControl(
          leading: const Icon(Icons.book),
          title: const Text('Title'),
          subtitle: const Text('Subtitle'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () {},
        ),
        glass: true,
      );
      expect(find.byType(ListTile), findsNothing);
      expect(find.byType(InkWell), findsNothing);
      expect(find.byType(GlassListTile), findsOneWidget);
      expect(find.byType(AdaptiveGlass), findsNothing);
      expect(find.byType(FushiAppleRow), findsOneWidget);
      expect(find.text('Title'), findsOneWidget);
      expect(find.text('Subtitle'), findsOneWidget);
      expect(find.byIcon(Icons.book), findsOneWidget);
      expect(find.byIcon(Icons.chevron_right), findsOneWidget);
    });

    testWidgets('glass tile taps, long-presses and activates with Enter', (
      WidgetTester tester,
    ) async {
      int taps = 0;
      int longPresses = 0;
      final List<bool> focus = <bool>[];
      await _pump(
        tester,
        FushiListTileControl(
          title: const Text('row'),
          onTap: () => taps++,
          onLongPress: () => longPresses++,
          onFocusChange: focus.add,
        ),
        glass: true,
      );
      await tester.tap(find.text('row'));
      await tester.pump();
      expect(taps, 1);
      await tester.longPress(find.text('row'));
      await tester.pump();
      expect(longPresses, 1);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(focus, contains(true));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(taps, 2);
    });

    testWidgets('disabled glass tile ignores taps and is not focusable', (
      WidgetTester tester,
    ) async {
      int taps = 0;
      final List<bool> focus = <bool>[];
      await _pump(
        tester,
        FushiListTileControl(
          title: const Text('row'),
          enabled: false,
          onTap: () => taps++,
          onFocusChange: focus.add,
        ),
        glass: true,
      );
      await tester.tap(find.text('row'));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(taps, 0);
      expect(focus, isEmpty);
    });

    // 选中态两种口径：选择型（默认）= 不铺底、行尾强调色对勾、文字不变色；
    // 导航型（调用点给 selectedTileColor）= 整行铺该底色。
    testWidgets('selected glass tile gets a visible highlight', (
      WidgetTester tester,
    ) async {
      Future<Color?> fillOf(bool selected, {Color? selectedTileColor}) async {
        await _pump(
          tester,
          FushiListTileControl(
            title: const Text('row'),
            selected: selected,
            selectedTileColor: selectedTileColor,
            onTap: () {},
          ),
          glass: true,
        );
        final AnimatedContainer box = tester.widget<AnimatedContainer>(
          find
              .descendant(
                of: find.byType(FushiAppleRow),
                matching: find.byType(AnimatedContainer),
              )
              .first,
        );
        return (box.decoration! as BoxDecoration).color;
      }

      final Color? unselected = await fillOf(false);
      expect(unselected!.a, 0);
      expect(find.byType(FushiAppleCheckmark), findsNothing);

      final Color? selected = await fillOf(true);
      expect(selected!.a, 0);
      expect(find.byType(FushiAppleCheckmark), findsOneWidget);
      final Text title = tester.widget<Text>(find.text('row'));
      expect(title.style, isNull); // 颜色来自 DefaultTextStyle
      final DefaultTextStyle style = tester.widget<DefaultTextStyle>(
        find
            .ancestor(
              of: find.text('row'),
              matching: find.byType(DefaultTextStyle),
            )
            .first,
      );
      final BuildContext ctx = tester.element(find.text('row'));
      expect(style.style.color, appleColorsOf(ctx).label);

      const Color navFill = Color(0xFF3366CC);
      final Color? navSelected = await fillOf(true, selectedTileColor: navFill);
      expect(navSelected, navFill);
      expect(find.byType(FushiAppleCheckmark), findsNothing);
    });
  });

  group('FushiExpansionTile', () {
    testWidgets('e-ink builds the original ExpansionTile', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        const FushiExpansionTile(title: Text('head'), children: <Widget>[]),
        glass: false,
        eink: true,
      );
      expect(find.byType(ExpansionTile), findsOneWidget);
    });

    testWidgets('Fushi design (non-glass) renders the Apple expansion row', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        const FushiExpansionTile(title: Text('head'), children: <Widget>[]),
        glass: false,
      );
      expect(find.byType(ExpansionTile), findsNothing);
      expect(find.byType(FushiAppleRow), findsOneWidget);
    });

    testWidgets('glass expands / collapses on tap and Enter', (
      WidgetTester tester,
    ) async {
      final List<bool> changes = <bool>[];
      await _pump(
        tester,
        FushiExpansionTile(
          title: const Text('head'),
          onExpansionChanged: changes.add,
          children: const <Widget>[Text('child')],
        ),
        glass: true,
      );
      expect(find.byType(ExpansionTile), findsNothing);
      expect(find.byType(FushiAppleRow), findsOneWidget);
      expect(find.text('child'), findsNothing);

      await tester.tap(find.text('head'));
      await tester.pumpAndSettle();
      expect(changes, <bool>[true]);
      expect(find.text('child'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(changes, <bool>[true, false]);
      expect(find.text('child'), findsNothing);
    });

    testWidgets('glass honours initiallyExpanded and an external controller', (
      WidgetTester tester,
    ) async {
      final ExpansibleController controller = ExpansibleController();
      addTearDown(controller.dispose);
      await _pump(
        tester,
        FushiExpansionTile(
          title: const Text('head'),
          initiallyExpanded: true,
          controller: controller,
          children: const <Widget>[Text('child')],
        ),
        glass: true,
      );
      expect(find.text('child'), findsOneWidget);
      controller.collapse();
      await tester.pumpAndSettle();
      expect(find.text('child'), findsNothing);
    });

    // 视频设置面板「字幕」分类下方整片灰：分类滚动视图挂着 PageStorageKey，其下
    // 不带 PageStorageKey 的展开区算出的存储标识与它完全相同，滚动写入的 double
    // 被 Expansible 当 bool? 读出而炸（release 下是灰色 ErrorWidget）。反方向
    // （展开写入的 bool 被滚动恢复当 double? 读）同样要不炸。
    Widget scrollHost({required bool showTile, int generation = 0}) {
      return MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: false,
          // 原 ExpansionTile（Expansible 的 PageStorage）只在墨水屏下还在。
          eink: true,
        ),
        home: Scaffold(
          // generation 变化 = 整个滚动视图换新元素（切走分类再切回来）。
          body: KeyedSubtree(
            key: ValueKey<int>(generation),
            child: ListView(
              key: const PageStorageKey<String>('settings-page'),
              children: <Widget>[
                if (showTile)
                  const FushiExpansionTile(
                    title: Text('head'),
                    children: <Widget>[Text('child')],
                  ),
                for (int i = 0; i < 40; i++)
                  SizedBox(height: 100, child: Text('row $i')),
              ],
            ),
          ),
        ),
      );
    }

    testWidgets('MD3 tile mounts after its scroll ancestor saved an offset', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(scrollHost(showTile: true));
      await tester.drag(find.byType(ListView), const Offset(0, -40));
      await tester.pumpAndSettle();

      await tester.pumpWidget(scrollHost(showTile: true, generation: 1));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('head'), findsOneWidget);
      // 偏移照常恢复：修复不能靠让滚动视图丢掉自己的记忆。
      final ScrollableState scrollable = tester.state<ScrollableState>(
        find.byType(Scrollable),
      );
      expect(scrollable.position.pixels, greaterThan(0));
    });

    testWidgets('MD3 tile expansion does not poison scroll offset restore', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(scrollHost(showTile: true));
      await tester.tap(find.text('head'));
      await tester.pumpAndSettle();
      expect(find.text('child'), findsOneWidget);

      await tester.pumpWidget(scrollHost(showTile: true, generation: 1));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('head'), findsOneWidget);
    });

    // 不能靠在展开区上方补 PageStorageKey 隔离：那个键也是展开区内所有后代的
    // 前缀，展开写入的 bool 会被子项里 TextField 的内部滚动视图当 double? 读
    // （PR #2069 首版让 Lapis 编辑器 / galgame 校准等整批测试红）；同级展开区
    // 也会共用同一个展开态槽、互相串。
    Widget keyedListHost(List<Widget> children, {int generation = 0}) {
      return MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
          textTheme: Typography.material2021().black,
          glass: FushiGlassMaterial.off,
          glassDesign: false,
          // 原 ExpansionTile（Expansible 的 PageStorage）只在墨水屏下还在。
          eink: true,
        ),
        home: Scaffold(
          body: KeyedSubtree(
            key: ValueKey<int>(generation),
            child: ListView(
              key: const PageStorageKey<String>('settings-page'),
              children: children,
            ),
          ),
        ),
      );
    }

    testWidgets('MD3 tile expansion does not poison scrollables in its body', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        keyedListHost(const <Widget>[
          FushiExpansionTile(
            title: Text('head'),
            children: <Widget>[TextField()],
          ),
        ]),
      );
      await tester.tap(find.text('head'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('MD3 sibling tiles do not share expansion state', (
      WidgetTester tester,
    ) async {
      List<Widget> tiles() => const <Widget>[
        FushiExpansionTile(title: Text('a'), children: <Widget>[Text('a1')]),
        FushiExpansionTile(title: Text('b'), children: <Widget>[Text('b1')]),
      ];
      await tester.pumpWidget(keyedListHost(tiles()));
      await tester.tap(find.text('a'));
      await tester.pumpAndSettle();
      expect(find.text('a1'), findsOneWidget);

      await tester.pumpWidget(keyedListHost(tiles(), generation: 1));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('b1'), findsNothing);
    });

    testWidgets('MD3 tile body keeps keyed descendant scroll offsets', (
      WidgetTester tester,
    ) async {
      Widget host(int generation) => keyedListHost(<Widget>[
        FushiExpansionTile(
          title: const Text('head'),
          initiallyExpanded: true,
          children: <Widget>[
            SizedBox(
              height: 200,
              child: ListView(
                key: const PageStorageKey<String>('inner'),
                children: <Widget>[
                  for (int i = 0; i < 20; i++)
                    SizedBox(height: 50, child: Text('inner $i')),
                ],
              ),
            ),
          ],
        ),
      ], generation: generation);
      await tester.pumpWidget(host(0));
      await tester.drag(find.text('inner 0'), const Offset(0, -120));
      await tester.pumpAndSettle();

      await tester.pumpWidget(host(1));
      await tester.pump();
      expect(tester.takeException(), isNull);
      final ScrollableState inner = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byKey(const PageStorageKey<String>('inner')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(inner.position.pixels, greaterThan(0));
    });
  });

  group('Divider / Card / Badge', () {
    testWidgets('MD3 builds the originals', (WidgetTester tester) async {
      await _pump(
        tester,
        const Column(
          children: <Widget>[
            FushiDividerControl(height: 1),
            SizedBox(height: 20, child: FushiVerticalDivider(width: 1)),
            FushiCardControl(child: Text('card')),
            FushiBadgeControl(child: Icon(Icons.mail)),
            FushiBadgeControl.count(count: 3, child: Icon(Icons.inbox)),
          ],
        ),
        glass: false,
      );
      expect(find.byType(Divider), findsOneWidget);
      expect(find.byType(VerticalDivider), findsOneWidget);
      expect(find.byType(Card), findsOneWidget);
      expect(find.byType(Badge), findsNWidgets(2));
      expect(find.byType(GlassCard), findsNothing);
    });

    testWidgets('glass builds solid Apple content widgets', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        const Column(
          children: <Widget>[
            FushiDividerControl(height: 1),
            SizedBox(height: 20, child: FushiVerticalDivider(width: 1)),
            FushiCardControl.outlined(child: Text('card')),
            FushiBadgeControl(child: Icon(Icons.mail)),
            FushiBadgeControl.count(count: 3, child: Icon(Icons.inbox)),
            FushiBadgeControl(label: Text('7'), child: Icon(Icons.alarm)),
            FushiBadgeControl(label: Text('new'), child: Icon(Icons.star)),
            FushiBadgeControl.count(
              count: 2,
              isLabelVisible: false,
              child: Icon(Icons.home),
            ),
          ],
        ),
        glass: true,
      );
      expect(find.byType(Divider), findsNothing);
      expect(find.byType(VerticalDivider), findsNothing);
      expect(find.byType(Card), findsNothing);
      expect(find.byType(Badge), findsNothing);
      // 内容层是实色：库的分隔线 / 容器取实色面，没有玻璃渲染层。
      expect(find.byType(GlassDivider), findsNWidgets(2));
      expect(find.byType(AdaptiveGlass), findsNothing);
      expect(find.byType(GlassCard), findsNothing);
      expect(find.byType(FushiAppleGroupSurface), findsOneWidget);
      expect(find.text('card'), findsOneWidget);
      final BuildContext ctx = tester.element(find.text('card'));
      final GlassContainer surface = tester.widget<GlassContainer>(
        find
            .descendant(
              of: find.byType(FushiAppleGroupSurface),
              matching: find.byType(GlassContainer),
            )
            .first,
      );
      expect(solidSurface(surface), isTrue);
      expect(surface.color, appleColorsOf(ctx).secondaryGroupedBackground);
      // 徽标是库的实色角标：systemRed + 白字；isLabelVisible:false 时角标仍在树里
      // （child 不重挂）但透明、不报数。
      GlassBadge badgeOf(IconData icon) => tester.widget<GlassBadge>(
        find.ancestor(of: find.byIcon(icon), matching: find.byType(GlassBadge)),
      );
      final Color red = appleColorsOf(ctx).destructive;
      expect(find.text('3'), findsOneWidget);
      expect(find.text('7'), findsOneWidget);
      expect(find.text('2'), findsNothing);
      for (final IconData icon in <IconData>[Icons.inbox, Icons.alarm]) {
        final GlassBadge badge = badgeOf(icon);
        expect(badge.surfaceStyle, GlassSurfaceStyle.solid);
        expect(badge.backgroundColor, red);
        expect(badge.textColor, Colors.white);
      }
      expect(badgeOf(Icons.mail).dotColor, red);
      // 库角标只有圆点与数字：文字标签画成圆点，文字进读屏。
      expect(badgeOf(Icons.star).dotColor, red);
      expect(badgeOf(Icons.star).semanticLabel, 'new');
      expect(badgeOf(Icons.home).dotColor, Colors.transparent);
      expect(badgeOf(Icons.home).semanticLabel, isEmpty);
    });

    testWidgets('toggling a glass badge keeps the child mounted (focus)', (
      WidgetTester tester,
    ) async {
      final FocusNode node = FocusNode();
      addTearDown(node.dispose);
      Widget build(bool visible) => FushiBadgeControl.count(
        count: 4,
        isLabelVisible: visible,
        child: Focus(focusNode: node, child: const Text('target')),
      );
      await _pump(tester, build(false), glass: true);
      node.requestFocus();
      await tester.pump();
      final State before = tester.state(find.byType(Focus).last);
      await _pump(tester, build(true), glass: true);
      expect(find.text('4'), findsOneWidget);
      expect(node.hasFocus, isTrue);
      expect(tester.state(find.byType(Focus).last), same(before));
    });
  });
}

/// 库的容器不公开自己的 surfaceStyle，读它传给子树的那一份。
bool solidSurface(GlassContainer container) =>
    (find
                .descendant(
                  of: find.byWidget(container),
                  matching: find.byType(InheritedGlassSurfaceStyle),
                )
                .evaluate()
                .first
                .widget
            as InheritedGlassSurfaceStyle)
        .surfaceStyle ==
    GlassSurfaceStyle.solid;
