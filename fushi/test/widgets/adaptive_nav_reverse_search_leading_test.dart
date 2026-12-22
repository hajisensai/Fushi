import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/adaptive_navigation.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiTooltip;
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/dart_decl_ast.dart';

// 2026-10-07 用户：「反转底栏方向要查词模块在左侧 移动端这个」。
//
// 手机底栏把「查词」拆成悬浮胶囊旁的独立按钮（MD3 = 大号 FAB，Apple = 圆形玻璃
// 钮），此前恒在右侧：开了「反转底栏方向」，胶囊里的目的地翻了，查词钮却还钉在
// 右边。现在反转时整条底栏镜像——查词钮在最左，胶囊目的地顺序与关闭时相反；
// 关闭时布局不变。键盘 / 手柄从最左往右走的顺序与视觉顺序一致。
void main() {
  // 首页 tab 顺序的缩影：首页 / 书架 / 视频 / 查词 / 设置。
  const List<AdaptiveNavItem> items = <AdaptiveNavItem>[
    AdaptiveNavItem(icon: Icons.home_outlined, label: '首页'),
    AdaptiveNavItem(icon: Icons.menu_book_outlined, label: '书架'),
    AdaptiveNavItem(icon: Icons.movie_outlined, label: '视频'),
    AdaptiveNavItem(icon: Icons.search, label: '查词'),
    AdaptiveNavItem(icon: Icons.tune_outlined, label: '设置'),
  ];
  const int searchIndex = 3;

  /// 按首页 `_buildMobileLayout` 的组装方式泵出手机宽度的底栏：反转时目的地
  /// 列表倒序、查词的视觉序号随之镜像，并把 `searchLeading` 设成反转值。
  Future<void> pumpBar(
    WidgetTester tester, {
    required bool reversed,
    bool glassDesign = false,
    bool minimized = false,
  }) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final List<AdaptiveNavItem> display = reversed
        ? items.reversed.toList()
        : items;
    final int search = reversed ? items.length - 1 - searchIndex : searchIndex;
    // 当前页 = 首页（视觉上反转时在最右）。
    final int current = reversed ? items.length - 1 : 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildFushiThemeData(
          scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
          textTheme: Typography.material2021().black,
          glass: glassDesign
              ? FushiGlassMaterial.premium
              : FushiGlassMaterial.off,
          glassDesign: glassDesign,
        ),
        themeAnimationDuration: Duration.zero,
        home: FushiGlassScope(
          child: FushiFocusRoot(
            child: Scaffold(
              body: const SizedBox.expand(),
              bottomNavigationBar: Builder(
                builder: (BuildContext context) => FocusTraversalGroup(
                  child: adaptiveBottomBar(
                    context: context,
                    currentIndex: current,
                    onTap: (_) {},
                    items: display,
                    glassSearchIndex: search,
                    showLabels: false,
                    searchLeading: reversed,
                    glassMinimized: minimized,
                    onGlassExpand: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder target(String id) => find.byWidgetPredicate(
    (Widget w) => w is FushiFocusTarget && w.id == FushiFocusId(id),
  );

  double centerX(WidgetTester tester, Finder finder) =>
      tester.getCenter(finder).dx;

  /// 某个目的地（按原始 [items] 序号）的焦点目标：MD3 的查词是 FAB
  /// （`nav-bar-fab`），其余（含 Apple 的搜索圆钮）是 `nav-bar-<视觉序号>`。
  Finder itemTarget(int itemIndex, {required bool reversed, bool fab = true}) {
    if (fab && itemIndex == searchIndex) return target('nav-bar-fab');
    final int visual = reversed ? items.length - 1 - itemIndex : itemIndex;
    return target('nav-bar-$visual');
  }

  /// 按视觉从左到右排的目的地标签。
  List<String> visualOrder(
    WidgetTester tester, {
    required bool reversed,
    bool fab = true,
  }) {
    final List<MapEntry<String, double>> xs =
        <MapEntry<String, double>>[
          for (int i = 0; i < items.length; i++)
            MapEntry<String, double>(
              items[i].label,
              centerX(tester, itemTarget(i, reversed: reversed, fab: fab)),
            ),
        ]..sort(
          (MapEntry<String, double> a, MapEntry<String, double> b) =>
              a.value.compareTo(b.value),
        );
    return <String>[for (final MapEntry<String, double> e in xs) e.key];
  }

  /// 从 [startId] 开始一路按「向右」，记录经过的焦点目标中心 x（走不动或回到
  /// 已走过的目标即停）。
  Future<List<double>> walkRight(WidgetTester tester, String startId) async {
    final FushiFocusController controller = FushiFocusRoot.controllerOf(
      tester.element(find.byKey(fushiMaterialNavKey)),
    );
    expect(controller.requestById(FushiFocusId(startId)), isTrue);
    await tester.pump();
    final List<String> seen = <String>[startId];
    final List<double> xs = <double>[centerX(tester, target(startId))];
    for (int step = 0; step < items.length + 2; step++) {
      if (!controller.move(FushiFocusDirection.right)) break;
      await tester.pump();
      final String id = controller.activeId!.value;
      if (seen.contains(id)) break;
      seen.add(id);
      xs.add(centerX(tester, target(id)));
    }
    return xs;
  }

  group('MD3 悬浮底栏', () {
    testWidgets('反转关：查词 FAB 在最右，目的地正序（与现状一致）', (WidgetTester tester) async {
      await pumpBar(tester, reversed: false);
      expect(visualOrder(tester, reversed: false), <String>[
        '首页',
        '书架',
        '视频',
        '设置',
        '查词',
      ]);
      final Rect fab = tester.getRect(target('nav-bar-fab'));
      final Rect bar = tester.getRect(find.byKey(fushiMaterialNavKey));
      expect(
        bar.right - fab.right,
        moreOrLessEquals(kAdaptiveNavFloatingMargin, epsilon: 1),
        reason: 'FAB 贴右侧留白',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('反转开：查词 FAB 在最左，其余目的地镜像', (WidgetTester tester) async {
      await pumpBar(tester, reversed: true);
      expect(visualOrder(tester, reversed: true), <String>[
        '查词',
        '设置',
        '视频',
        '书架',
        '首页',
      ]);
      final Rect fab = tester.getRect(target('nav-bar-fab'));
      final Rect bar = tester.getRect(find.byKey(fushiMaterialNavKey));
      expect(
        fab.left - bar.left,
        moreOrLessEquals(kAdaptiveNavFloatingMargin, epsilon: 1),
        reason: 'FAB 贴左侧留白，与关闭时镜像',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('反转开：方向键从查词 FAB 向右遍历，顺序与视觉顺序一致', (WidgetTester tester) async {
      await pumpBar(tester, reversed: true);
      final List<double> xs = await walkRight(tester, 'nav-bar-fab');
      expect(xs.length, items.length, reason: 'FAB + 4 个胶囊目的地都走到');
      for (int i = 1; i < xs.length; i++) {
        expect(xs[i], greaterThan(xs[i - 1]), reason: '第 $i 步应在上一步右边');
      }
    });

    testWidgets('反转关：方向键从首页向右遍历，最后到查词 FAB', (WidgetTester tester) async {
      await pumpBar(tester, reversed: false);
      final List<double> xs = await walkRight(tester, 'nav-bar-0');
      expect(xs.length, items.length);
      for (int i = 1; i < xs.length; i++) {
        expect(xs[i], greaterThan(xs[i - 1]));
      }
      expect(xs.last, centerX(tester, target('nav-bar-fab')));
    });

    testWidgets('反转开：Tab 键遍历顺序与视觉顺序一致', (WidgetTester tester) async {
      await pumpBar(tester, reversed: true);
      final FushiFocusController controller = FushiFocusRoot.controllerOf(
        tester.element(find.byKey(fushiMaterialNavKey)),
      );
      expect(controller.requestById(const FushiFocusId('nav-bar-fab')), isTrue);
      await tester.pump();
      final List<double> xs = <double>[centerX(tester, target('nav-bar-fab'))];
      for (int i = 1; i < items.length; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final FushiFocusId? id = controller.activeId;
        expect(id, isNotNull);
        xs.add(centerX(tester, target(id!.value)));
      }
      for (int i = 1; i < xs.length; i++) {
        expect(xs[i], greaterThan(xs[i - 1]), reason: 'Tab 第 $i 步应往右');
      }
    });
  });

  group('MD3 悬浮底栏随滚动收起', () {
    // 收起小胶囊与 FAB 分居两端：关闭反转时小胶囊在最左、FAB 在最右；开启反转
    // 时整条镜像——FAB 在最左、小胶囊缩到最右。
    testWidgets('反转关：小胶囊在左，FAB 在右', (WidgetTester tester) async {
      await pumpBar(tester, reversed: false, minimized: true);
      final Finder mini = target('nav-mini-bar');
      expect(mini, findsOneWidget);
      expect(centerX(tester, mini), lessThan(195));
      expect(centerX(tester, target('nav-bar-fab')), greaterThan(195));
      expect(tester.takeException(), isNull);
    });

    testWidgets('反转开：FAB 在左，小胶囊缩到右', (WidgetTester tester) async {
      await pumpBar(tester, reversed: true, minimized: true);
      final Finder mini = target('nav-mini-bar');
      expect(mini, findsOneWidget);
      expect(centerX(tester, target('nav-bar-fab')), lessThan(195));
      expect(centerX(tester, mini), greaterThan(195));
      expect(tester.takeException(), isNull);
    });
  });

  group('MD3 悬浮底栏放不下时的相机模式条', () {
    // 手机常见的 7 个 tab（首页 / 书架 / 漫画 / 视频 / 浏览 / 查词 / 设置），
    // 在 320 宽（最窄手机）一屏放不下：条带横拨着看，不收进「更多」，全部目的地都
    // 在条里；反转时整条镜像。
    const List<AdaptiveNavItem> seven = <AdaptiveNavItem>[
      AdaptiveNavItem(icon: Icons.home_outlined, label: '首页'),
      AdaptiveNavItem(icon: Icons.menu_book_outlined, label: '书架'),
      AdaptiveNavItem(icon: Icons.collections_outlined, label: '漫画'),
      AdaptiveNavItem(icon: Icons.movie_outlined, label: '视频'),
      AdaptiveNavItem(icon: Icons.explore_outlined, label: '浏览'),
      AdaptiveNavItem(icon: Icons.search, label: '查词'),
      AdaptiveNavItem(icon: Icons.tune_outlined, label: '设置'),
    ];
    const int sevenSearch = 5;

    Future<void> pumpSeven(
      WidgetTester tester, {
      required bool reversed,
    }) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final List<AdaptiveNavItem> display = reversed
          ? seven.reversed.toList()
          : seven;
      await tester.pumpWidget(
        MaterialApp(
          home: FushiFocusRoot(
            child: Scaffold(
              body: const SizedBox.expand(),
              bottomNavigationBar: Builder(
                builder: (BuildContext context) => adaptiveBottomBar(
                  context: context,
                  currentIndex: reversed ? seven.length - 1 : 0,
                  onTap: (_) {},
                  items: display,
                  glassSearchIndex: reversed
                      ? seven.length - 1 - sevenSearch
                      : sevenSearch,
                  showLabels: false,
                  searchLeading: reversed,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// 条里的目的地标签（不含查词 FAB），按视觉从左到右排。
    List<String> stripOrder(WidgetTester tester, {required bool reversed}) {
      final List<AdaptiveNavItem> display = reversed
          ? seven.reversed.toList()
          : seven;
      final List<MapEntry<String, double>> xs =
          <MapEntry<String, double>>[
            for (int v = 0; v < display.length; v++)
              if (target('nav-bar-$v').evaluate().isNotEmpty)
                MapEntry<String, double>(
                  display[v].label,
                  centerX(tester, target('nav-bar-$v')),
                ),
          ]..sort(
            (MapEntry<String, double> a, MapEntry<String, double> b) =>
                a.value.compareTo(b.value),
          );
      return <String>[for (final MapEntry<String, double> e in xs) e.key];
    }

    testWidgets('反转关：六个目的地都在条里按用户顺序排，FAB 在右', (WidgetTester tester) async {
      await pumpSeven(tester, reversed: false);
      expect(stripOrder(tester, reversed: false), <String>[
        '首页',
        '书架',
        '漫画',
        '视频',
        '浏览',
        '设置',
      ]);
      expect(
        centerX(tester, target('nav-bar-0')),
        lessThan(centerX(tester, target('nav-bar-fab'))),
        reason: '当前页（首页）在 FAB 左边',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('反转开：同一批目的地倒序，FAB 在左', (WidgetTester tester) async {
      await pumpSeven(tester, reversed: true);
      expect(stripOrder(tester, reversed: true), <String>[
        '设置',
        '浏览',
        '视频',
        '漫画',
        '书架',
        '首页',
      ]);
      expect(
        centerX(tester, target('nav-bar-fab')),
        lessThan(centerX(tester, target('nav-bar-${seven.length - 1}'))),
        reason: '当前页（首页）在 FAB 右边',
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('Apple 玻璃底栏', () {
    // Apple 平铺底栏是库的 GlassTabBar.minimizable，整条栏只是一个
    // GamepadNavCluster 焦点站（e03c069c280 / bc47e107bee），不再有逐格
    // `nav-bar-<序号>` 焦点目标；按各格图标外的 FushiTooltip（名称）取位置。
    // 库在透镜下另挂一行选中态图标，同名可能有两份，横坐标相同，取第一份。
    List<String> appleVisualOrder(WidgetTester tester) {
      final List<MapEntry<String, double>> xs =
          <MapEntry<String, double>>[
            for (final AdaptiveNavItem item in items)
              MapEntry<String, double>(
                item.label,
                tester
                    .getCenter(
                      find
                          .byWidgetPredicate(
                            (Widget w) =>
                                w is FushiTooltip && w.message == item.label,
                          )
                          .first,
                    )
                    .dx,
              ),
          ]..sort(
            (MapEntry<String, double> a, MapEntry<String, double> b) =>
                a.value.compareTo(b.value),
          );
      return <String>[for (final MapEntry<String, double> e in xs) e.key];
    }

    testWidgets('反转关：搜索圆钮在最右', (WidgetTester tester) async {
      await pumpBar(tester, reversed: false, glassDesign: true);
      expect(appleVisualOrder(tester), <String>['首页', '书架', '视频', '设置', '查词']);
    });

    testWidgets('反转开：搜索圆钮在最左，其余镜像', (WidgetTester tester) async {
      await pumpBar(tester, reversed: true, glassDesign: true);
      expect(appleVisualOrder(tester), <String>['查词', '设置', '视频', '书架', '首页']);
    });
  });

  test('首页手机布局把「反转底栏方向」传给底栏的 searchLeading', () {
    // 按语法树取方法体，不靠「下一个成员」的字面量当终点（那个成员一删就红）。
    final String body = DartSource.file(
      'lib/src/pages/implementations/home_page.dart',
    ).bodyCode('_buildMobileLayout');
    expect(
      body,
      contains(
        'final bool reversed = appModel.prefsRepo.reverseNavigationBar;',
      ),
    );
    expect(body, contains('searchLeading: reversed,'));
  });
}
