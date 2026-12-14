import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show FushiGlassMaterial, FushiGlassTheme;
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart'
    show FushiIconButtonControl;

/// 库页 M3E 浮动工具栏的共享件：滚动驱动显隐、弹簧收起、悬浮动作组的上下文切换。
void main() {
  ScrollUpdateNotification update(
    BuildContext context, {
    required double pixels,
    required double delta,
    Axis axis = Axis.vertical,
  }) {
    return ScrollUpdateNotification(
      metrics: FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: 5000,
        pixels: pixels,
        viewportDimension: 600,
        axisDirection: axis == Axis.vertical
            ? AxisDirection.down
            : AxisDirection.right,
        devicePixelRatio: 1,
      ),
      context: context,
      scrollDelta: delta,
    );
  }

  testWidgets('下行累计越过阈值才收起，上行越过阈值或回顶弹回；横滚不算', (WidgetTester tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          ctx = context;
          return const SizedBox();
        },
      ),
    );
    final FushiFloatingChromeController controller =
        FushiFloatingChromeController();
    addTearDown(controller.dispose);

    // 首屏（离顶不足）下滚不收：用户还看得见页头。
    controller.handleScrollNotification(update(ctx, pixels: 30, delta: 30));
    expect(controller.visible, isTrue);
    // 一次手势结束，累计清零。
    controller.handleScrollNotification(
      ScrollEndNotification(
        metrics: update(ctx, pixels: 30, delta: 0).metrics,
        context: ctx,
      ),
    );

    // 微抖不收。
    controller.handleScrollNotification(update(ctx, pixels: 200, delta: 10));
    expect(controller.visible, isTrue);
    controller.handleScrollNotification(update(ctx, pixels: 220, delta: 20));
    expect(controller.visible, isFalse, reason: '同向累计 30 > 24 且已离顶');

    // 横滚卡片行的通知不影响显隐。
    controller.handleScrollNotification(
      update(ctx, pixels: 100, delta: -200, axis: Axis.horizontal),
    );
    expect(controller.visible, isFalse);

    controller.handleScrollNotification(update(ctx, pixels: 210, delta: -10));
    expect(controller.visible, isFalse, reason: '反向微抖不弹回');
    controller.handleScrollNotification(update(ctx, pixels: 180, delta: -30));
    expect(controller.visible, isTrue);

    controller.hide();
    controller.handleScrollNotification(update(ctx, pixels: 0, delta: -5));
    expect(controller.visible, isTrue, reason: '回到顶部立刻弹回');
  });

  testWidgets('FushiSpringReveal：收起后零高度、不接指针；maintainState=false 时卸掉子树', (
    WidgetTester tester,
  ) async {
    Widget build({required bool visible, bool maintainState = true}) =>
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[
                FushiSpringReveal(
                  visible: visible,
                  maintainState: maintainState,
                  child: const SizedBox(
                    key: ValueKey<String>('probe'),
                    height: 56,
                    width: 200,
                  ),
                ),
              ],
            ),
          ),
        );

    await tester.pumpWidget(build(visible: true));
    expect(tester.getSize(find.byType(FushiSpringReveal)).height, 56);

    await tester.pumpWidget(build(visible: false));
    await tester.pump(const Duration(milliseconds: 16));
    final double midway = tester.getSize(find.byType(FushiSpringReveal)).height;
    expect(midway, lessThan(56), reason: '弹簧收起中，高度在过渡');
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(FushiSpringReveal)).height, 0);
    expect(
      find.byKey(const ValueKey<String>('probe')),
      findsOneWidget,
      reason: '默认保活：State 与焦点注册不随收起丢失',
    );

    await tester.pumpWidget(build(visible: true));
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(FushiSpringReveal)).height, 56);

    await tester.pumpWidget(build(visible: false, maintainState: false));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('probe')), findsNothing);
  });

  testWidgets('焦点走进收起的工具区时立刻弹回', (WidgetTester tester) async {
    final FushiFloatingChromeController controller =
        FushiFloatingChromeController(visible: false);
    addTearDown(controller.dispose);
    final FocusNode node = FocusNode();
    addTearDown(node.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FushiFloatingChromeScope(
            controller: controller,
            child: FushiFloatingChromeOverlay(
              chrome: Focus(
                focusNode: node,
                child: const SizedBox(
                  key: ValueKey<String>('chrome'),
                  height: 48,
                  width: 100,
                ),
              ),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.visible, isFalse);
    node.requestFocus();
    await tester.pumpAndSettle();
    expect(controller.visible, isTrue);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey<String>('chrome'))).dy,
      tester.getTopLeft(find.byType(FushiFloatingChromeOverlay)).dy,
    );
  });

  testWidgets('叠放工具区：显隐只滑动、不改内容区尺寸；内容拿到恒定的顶部 inset', (
    WidgetTester tester,
  ) async {
    final FushiFloatingChromeController controller =
        FushiFloatingChromeController();
    addTearDown(controller.dispose);
    final List<double> insets = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FushiFloatingChromeScope(
            controller: controller,
            child: FushiFloatingChromeOverlay(
              chrome: const SizedBox(
                key: ValueKey<String>('chrome'),
                height: 56,
              ),
              child: Builder(
                builder: (BuildContext context) {
                  insets.add(FushiFloatingChromeInset.of(context));
                  return const SizedBox.expand(
                    key: ValueKey<String>('content'),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Size content = tester.getSize(
      find.byKey(const ValueKey<String>('content')),
    );
    // 顶层工具行整体按 [kFushiFloatingCapsuleScale] 缩：56 高的工具行在屏幕上
    // 占 56 × scale，让位（inset）也按缩后的高度算。
    const double scaledChrome = 56 * kFushiFloatingCapsuleScale;
    expect(insets.last, moreOrLessEquals(scaledChrome));

    controller.hide();
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(const ValueKey<String>('content'))),
      content,
    );
    expect(insets.last, moreOrLessEquals(scaledChrome), reason: 'inset 不随显隐变');
    expect(
      tester.getRect(find.byKey(const ValueKey<String>('chrome'))).bottom,
      lessThanOrEqualTo(
        tester.getTopLeft(find.byType(FushiFloatingChromeOverlay)).dy,
      ),
      reason: '收起后整条滑出叠放区',
    );

    controller.show();
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byKey(const ValueKey<String>('content'))),
      content,
    );
  });

  testWidgets('版面修正带来的位移不算用户滚动：视口高度变了 / 底部夹紧都不切显隐', (
    WidgetTester tester,
  ) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      Builder(
        builder: (BuildContext context) {
          ctx = context;
          return const SizedBox();
        },
      ),
    );
    final FushiFloatingChromeController controller =
        FushiFloatingChromeController();
    addTearDown(controller.dispose);
    ScrollUpdateNotification at({
      required double pixels,
      required double delta,
      double max = 5000,
      double viewport = 600,
    }) => ScrollUpdateNotification(
      metrics: FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: max,
        pixels: pixels,
        viewportDimension: viewport,
        axisDirection: AxisDirection.down,
        devicePixelRatio: 1,
      ),
      context: ctx,
      scrollDelta: delta,
    );

    controller.handleScrollNotification(at(pixels: 300, delta: 100));
    expect(controller.visible, isFalse);
    // 收起让视口变高，同一视图的位置被夹紧：负位移但不是用户往回滚。
    controller.handleScrollNotification(
      at(pixels: 250, delta: -50, viewport: 650),
    );
    expect(controller.visible, isFalse, reason: '视口高度变化的那一帧不计方向');
    // 停在底部的负位移 = 内容变短后的夹紧。
    controller.handleScrollNotification(
      at(pixels: 4000, delta: -60, max: 4000, viewport: 650),
    );
    expect(controller.visible, isFalse, reason: '底部夹紧不弹回');
    // 用户真的往回滚（离开底部）照常弹回。
    controller.handleScrollNotification(
      at(pixels: 3900, delta: -100, max: 4000, viewport: 650),
    );
    expect(controller.visible, isTrue);
  });

  testWidgets('悬浮动作组画出登记的页头动作，动作集合变了做交叉切换', (WidgetTester tester) async {
    final FushiShellActionsSlot slot = FushiShellActionsSlot();
    addTearDown(slot.dispose);
    final ValueNotifier<bool> selecting = ValueNotifier<bool>(false);
    addTearDown(selecting.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FushiShellTitleScope(
            title: 'Video',
            actionsSlot: slot,
            child: Column(
              children: <Widget>[
                Align(
                  alignment: Alignment.centerRight,
                  child: FushiFloatingActionsPill(slot: slot),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: selecting,
                  builder: (BuildContext context, bool value, Widget? _) =>
                      FushiPageHeader.customTitle(
                        title: const SizedBox.shrink(),
                        actions: value
                            ? <Widget>[
                                FushiIconButton(
                                  key: const ValueKey<String>('exit'),
                                  tooltip: 'exit',
                                  icon: Icons.close,
                                  onTap: () => selecting.value = false,
                                ),
                              ]
                            : <Widget>[
                                FushiIconButton(
                                  key: const ValueKey<String>('refresh'),
                                  tooltip: 'refresh',
                                  icon: Icons.refresh,
                                  onTap: () {},
                                ),
                                FushiIconButton(
                                  key: const ValueKey<String>('collections'),
                                  tooltip: 'collections',
                                  icon: Icons.collections_bookmark_outlined,
                                  onTap: () {},
                                ),
                              ],
                      ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder pill = find.byType(FushiFloatingActionsPill);
    expect(
      find.descendant(
        of: pill,
        matching: find.byKey(const ValueKey<String>('refresh')),
      ),
      findsOneWidget,
      reason: '页头动作登记进槽、由悬浮动作组画出',
    );
    expect(
      find.descendant(of: pill, matching: find.byType(FushiFloatingPill)),
      findsOneWidget,
    );

    selecting.value = true;
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(
      find.descendant(
        of: pill,
        matching: find.byKey(const ValueKey<String>('refresh')),
      ),
      findsOneWidget,
      reason: '切换途中旧组还在淡出（交叉切换，不是硬切）',
    );
    expect(
      find.descendant(
        of: pill,
        matching: find.byKey(const ValueKey<String>('exit')),
      ),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('refresh')), findsNothing);
    expect(find.byKey(const ValueKey<String>('exit')), findsOneWidget);
  });

  group('FushiFloatingToolbarSurface 高度是定值', () {
    // 库页工具行的真实形态：40 高的搜索框 + 行尾按钮组胶囊，胶囊里是命中盒
    // 44 的图标按钮（tag_filter_bar 的 pinActions 形态）。
    Widget toolbarRow({required double height}) {
      Widget action(IconData icon) => FushiIconButtonControl(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        icon: Icon(icon, size: 20),
        onPressed: () {},
      );
      return MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: Row(
              children: <Widget>[
                SizedBox(
                  key: const ValueKey<String>('search'),
                  width: 200,
                  height: height,
                ),
                FushiFloatingToolbarSurface(
                  key: const ValueKey<String>('pill'),
                  height: height,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      action(Icons.settings_outlined),
                      action(Icons.checklist),
                      action(Icons.tune),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    testWidgets('内容命中盒比胶囊高时不撑高胶囊：与并排的搜索框等高', (WidgetTester tester) async {
      await tester.pumpWidget(toolbarRow(height: 40));
      final double search = tester
          .getSize(find.byKey(const ValueKey<String>('search')))
          .height;
      final double pill = tester
          .getSize(find.byKey(const ValueKey<String>('pill')))
          .height;
      expect(search, 40);
      expect(pill, search, reason: '按钮组胶囊必须与同一行的搜索框等高');
      expect(tester.takeException(), isNull);
    });

    testWidgets('缺省高度恒为紧凑档 56，与内容多高无关', (WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: Row(
                children: <Widget>[
                  const FushiFloatingToolbarSurface(
                    key: ValueKey<String>('short'),
                    child: SizedBox(width: 20, height: 10),
                  ),
                  FushiFloatingToolbarSurface(
                    key: const ValueKey<String>('tall'),
                    child: IconButton(
                      constraints: const BoxConstraints(
                        minWidth: 64,
                        minHeight: 64,
                      ),
                      icon: const Icon(Icons.search),
                      onPressed: () {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      for (final String key in <String>['short', 'tall']) {
        expect(
          tester.getSize(find.byKey(ValueKey<String>(key))).height,
          kFushiFloatingToolbarCompactExtent,
          reason: key,
        );
      }
      expect(tester.takeException(), isNull);
    });
  });

  // 外壳动作组的「换组身份」与排版看的是同一份列表
  // （[FushiShellHeaderActions.resolvedActions]）：Apple macOS 档的
  // appleDesktopActions 增减（音乐库进出推荐分区时的「刷新」）要换 key、走整组
  // 交叉切换、连同收纳回差状态一起重建；其余档这份动作不排出，签名也不受影响。
  group('外壳动作组签名含 appleDesktopActions（只在 Apple macOS 档）', () {
    Future<Set<Key>> pillKeys(
      WidgetTester tester, {
      required bool apple,
      required FushiShellActionsSlot slot,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            platform: TargetPlatform.macOS,
            extensions: <ThemeExtension<dynamic>>[
              FushiGlassTheme(FushiGlassMaterial.off, glassDesign: apple),
            ],
          ),
          themeAnimationDuration: Duration.zero,
          home: Scaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: FushiFloatingActionsPill(slot: slot),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return keysNow(tester);
    }

    FushiShellHeaderActions actionsWith({required bool refresh}) =>
        FushiShellHeaderActions(
          appleDesktopActions: <Widget>[
            if (refresh)
              FushiIconButton(
                key: const ValueKey<String>('desktop-refresh'),
                tooltip: 'refresh',
                icon: Icons.refresh,
                onTap: () {},
              ),
          ],
          actions: <Widget>[
            FushiIconButton(
              key: const ValueKey<String>('search'),
              tooltip: 'search',
              icon: Icons.search,
              onTap: () {},
            ),
          ],
        );

    for (final bool apple in <bool>[true, false]) {
      testWidgets(apple ? 'Apple macOS 档：增减即换组' : 'M3E：签名不变', (
        WidgetTester tester,
      ) async {
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final FushiShellActionsSlot slot = FushiShellActionsSlot();
        addTearDown(slot.dispose);
        final Object owner = Object();

        slot.claim(owner, visible: true, actions: actionsWith(refresh: true));
        final Set<Key> withRefresh = await pillKeys(
          tester,
          apple: apple,
          slot: slot,
        );
        expect(withRefresh, hasLength(1));
        expect(
          find.byKey(const ValueKey<String>('desktop-refresh')),
          apple ? findsOneWidget : findsNothing,
        );

        slot.claim(owner, visible: true, actions: actionsWith(refresh: false));
        await tester.pumpAndSettle();
        final Set<Key> without = keysNow(tester);
        expect(without, hasLength(1));
        if (apple) {
          expect(without, isNot(equals(withRefresh)), reason: '刷新钮增减算换组');
        } else {
          expect(without, equals(withRefresh), reason: 'M3E 不排出 desktop 动作');
        }
        expect(tester.takeException(), isNull);
      });
    }
  });
}

/// 悬浮动作组当前的换组 key：包住动作组本体（私有 `_FloatingActionsBody`）的
/// `KeyedSubtree(key: ValueKey<Object>(签名))`。
Set<Key> keysNow(WidgetTester tester) => <Key>{
  for (final KeyedSubtree w in tester.widgetList<KeyedSubtree>(
    find.descendant(
      of: find.byType(FushiFloatingActionsPill),
      matching: find.byType(KeyedSubtree),
    ),
  ))
    if (w.key != null &&
        w.child.runtimeType.toString() == '_FloatingActionsBody')
      w.key!,
};
