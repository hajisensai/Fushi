// 首页各模块 × 墨水屏模式（eink）的行为守卫。
//
// 主题层早就把 ColorScheme 塌成纯黑白（`buildEinkColorScheme`）：所有 surface
// container 等于页面底色、所有强调色等于前景色。但首页的组件层此前零处读 eink——
// 靠「container 色差」表达的东西（分区卡、底栏 / 侧栏、迷你条、选中药丸、进度条
// 轨道）全部消失，靠 alpha 叠层表达的东西（热力图深浅、标签 chip、拖放罩、封面
// 进度条轨道）全部变成抖动灰，不定态进度条与淡入动画则是持续局部刷新的残影。
//
// 这里每条都把 `FushiEinkTheme(true)` 塞进 ThemeData 走产品代码真正的 eink 分支，
// 断言的是渲染出来的颜色 / 边 / 时长，而不是「代码里出现了 isEinkTheme」；只有
// 页面级（需要 AppModel）的几处退化成源码守卫。
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/sync/remote_download_progress_badge.dart';
import 'package:fushi/src/utils/adaptive/adaptive_navigation.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/nav_shape.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/pages/shared/library_section_tabs.dart';
import 'package:fushi/src/utils/components/library_section_tab.dart';
import 'package:fushi_core/fushi_core.dart';
import '../helpers/glass_unwrap.dart';
import '../helpers/theme_fixture.dart';

/// 最小 eink 主题：白底黑字的纯黑白 scheme + 扩展标志，与产品 `_buildThemeData`
/// 的 eink 分支同源（这里只需要颜色角色塌缩这一层）。
ThemeData _einkTheme() => ThemeData(
  colorScheme: buildEinkColorScheme(Brightness.light),
  extensions: const <ThemeExtension<dynamic>>[FushiEinkTheme(true)],
);

Widget _wrap(Widget child, {bool eink = true}) => MaterialApp(
  theme: eink ? _einkTheme() : ThemeData(),
  home: FushiFocusRoot(child: Scaffold(body: child)),
);

void main() {
  group('主题层', () {
    late FushiDatabase db;
    late ThemeNotifier notifier;

    setUp(() {
      db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      notifier = ThemeNotifier(db, () => const TextTheme());
      notifier.loadFromPrefsSnapshot(<String, String>{
        'eink_mode': PrefCodec.encode(true),
      });
    });

    tearDown(() async {
      notifier.dispose();
      await db.close();
    });

    test('hover / highlight 叠层归零：NoSplash 之外的两层 alpha 灰也不画', () {
      final ThemeData theme = notifier.theme;
      expect(theme.hoverColor, Colors.transparent);
      expect(theme.highlightColor, Colors.transparent);
    });

    test('tonal 按钮与 FAB 有描边：填充色塌成底色后靠边把按钮体画回来', () {
      final ThemeData theme = notifier.theme;
      final BorderSide? buttonSide = theme.filledButtonTheme.style?.side
          ?.resolve(<WidgetState>{});
      expect(buttonSide, isNotNull);
      expect(buttonSide!.style, BorderStyle.solid);
      expect(buttonSide.color, theme.colorScheme.outline);

      final ShapeBorder? fabShape = theme.floatingActionButtonTheme.shape;
      expect(fabShape, isA<RoundedRectangleBorder>());
      expect(
        (fabShape! as RoundedRectangleBorder).side.style,
        BorderStyle.solid,
      );
    });
  });

  testWidgets('einkSafeProgressValue：eink 下不定态钉成 0，确定值原样', (
    WidgetTester tester,
  ) async {
    late BuildContext einkContext;
    late BuildContext plainContext;
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (BuildContext context) {
            einkContext = context;
            return Theme(
              data: ThemeData(),
              child: Builder(
                builder: (BuildContext inner) {
                  plainContext = inner;
                  return const SizedBox.shrink();
                },
              ),
            );
          },
        ),
      ),
    );
    expect(einkSafeProgressValue(einkContext, null), 0);
    expect(einkSafeProgressValue(einkContext, 0.4), 0.4);
    expect(einkSafeProgressValue(plainContext, null), isNull);
    expect(einkSafeProgressValue(plainContext, 0.4), 0.4);
  });

  group('自绘导航', () {
    const List<AdaptiveNavItem> items = <AdaptiveNavItem>[
      AdaptiveNavItem(
        icon: Icons.home_outlined,
        selectedIcon: Icons.home,
        label: '首页',
      ),
      AdaptiveNavItem(icon: Icons.search, label: '词典'),
    ];

    Color? selectedShapeColor(WidgetTester tester) {
      // 选中项图标背后的专属多边形（[NavMorphShape] 里那块 ShapeDecoration）。
      final DecoratedBox box = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byType(NavMorphShape),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      return (box.decoration as ShapeDecoration).color;
    }

    testWidgets('底栏选中多边形反色：底色前景、图标底色', (WidgetTester tester) async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (BuildContext context) => adaptiveBottomBar(
              context: context,
              currentIndex: 0,
              onTap: (_) {},
              items: items,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final ColorScheme colors = buildEinkColorScheme(Brightness.light);
      expect(
        selectedShapeColor(tester),
        colors.onSurface,
        reason: '选中多边形必须是实心前景色',
      );
      expect(
        // 只认能点到的那份：悬浮底栏常驻一枚透明 + IgnorePointer 的「最小化小
        // 胶囊」，里面也有当前项图标，那份不是这里要钉的药丸。
        tester.widget<Icon>(find.byIcon(Icons.home).hitTestable()).color,
        colors.surface,
        reason: '反色多边形上的图标用底色',
      );

      // 悬浮胶囊一圈前景色描边（eink 不画阴影）。
      expect(_floatingNavOutline(tester), colors.outline);
    });

    testWidgets('侧栏尾侧描边', (WidgetTester tester) async {
      await tester.pumpWidget(
        _wrap(
          Row(
            children: <Widget>[
              Builder(
                builder: (BuildContext context) => adaptiveNavRail(
                  context: context,
                  currentIndex: 0,
                  onTap: (_) {},
                  items: items,
                ),
              ),
              const Expanded(child: SizedBox.expand()),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      // 悬浮侧轨面板一圈前景色描边。
      expect(
        _floatingNavOutline(tester),
        buildEinkColorScheme(Brightness.light).outline,
      );
    });

    testWidgets('非 eink 主题原样：悬浮胶囊 tertiary 选中多边形、无边线', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (BuildContext context) => adaptiveBottomBar(
              context: context,
              currentIndex: 0,
              onTap: (_) {},
              items: items,
            ),
          ),
          eink: false,
        ),
      );
      await tester.pumpAndSettle();
      // M3E 悬浮底栏是 vibrant tertiaryContainer 胶囊，选中多边形深一阶 tertiary。
      expect(selectedShapeColor(tester), ThemeData().colorScheme.tertiary);
      expect(
        tester.widget<Material>(find.byKey(fushiMaterialNavKey)).shape,
        isNull,
      );
    });
  });

  group('FushiTagChip surface 色调', () {
    BoxDecoration chipDecoration(WidgetTester tester) {
      return tester
              .widget<AnimatedContainer>(find.byType(AnimatedContainer))
              .decoration!
          as BoxDecoration;
    }

    testWidgets('未选中：实心底色 + 描边，不再是 overlay 塌成的隐形药丸', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _wrap(const FushiTagChip(label: '下载中', tone: FushiTagChipTone.surface)),
      );
      final BoxDecoration d = chipDecoration(tester);
      final ColorScheme colors = buildEinkColorScheme(Brightness.light);
      expect(d.color, colors.surface);
      expect(d.color!.a, 1.0, reason: '零 alpha 叠层');
      expect(d.border, isNotNull);
      expect((d.border! as Border).top.color, colors.outline);
    });

    testWidgets('选中：反色填充，文字用底色', (WidgetTester tester) async {
      await tester.pumpWidget(
        _wrap(
          const FushiTagChip(
            label: '失败',
            tone: FushiTagChipTone.surface,
            selected: true,
          ),
        ),
      );
      final BoxDecoration d = chipDecoration(tester);
      final ColorScheme colors = buildEinkColorScheme(Brightness.light);
      expect(d.color, colors.onSurface);
      expect(tester.widget<Text>(find.text('失败')).style?.color, colors.surface);
      expect(
        tester
            .widget<AnimatedContainer>(find.byType(AnimatedContainer))
            .duration,
        Duration.zero,
        reason: '状态切换不补间',
      );
    });

    testWidgets('dimmed 不走 40% alpha 文字', (WidgetTester tester) async {
      await tester.pumpWidget(
        _wrap(
          const FushiTagChip(
            label: '已完成',
            tone: FushiTagChipTone.surface,
            dimmed: true,
          ),
        ),
      );
      expect(tester.widget<Text>(find.text('已完成')).style?.color?.a, 1.0);
    });
  });

  group('不定态进度', () {
    testWidgets('adaptiveIndicator：eink 沙漏在 tight 小容器里随容器缩、不被裁', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (BuildContext context) => Center(
              child: SizedBox(
                width: 16,
                height: 16,
                child: adaptiveIndicator(context: context),
              ),
            ),
          ),
        ),
      );
      final Finder icon = find.byIcon(Icons.hourglass_top);
      expect(icon, findsOneWidget);
      // 字形本身仍是默认 24（布局尺寸），靠 FittedBox 的缩放变换落进容器：
      // 全局矩形 ≤ 16×16 且整个在容器内，不再被裁。
      expect(tester.getSize(icon), const Size(24, 24));
      final Rect box = tester.getRect(find.byType(FittedBox));
      expect(box.size, const Size(16, 16));
      final Rect glyph = tester.getRect(icon);
      expect(glyph.width, lessThanOrEqualTo(16.0));
      expect(box.contains(glyph.topLeft), isTrue);
      expect(
        box.contains(glyph.bottomRight - const Offset(0.01, 0.01)),
        isTrue,
      );
    });

    testWidgets('adaptiveIndicator：eink 下不定态是静止沙漏，确定值照画环', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (BuildContext context) => Row(
              children: <Widget>[
                adaptiveIndicator(context: context),
                adaptiveIndicator(context: context, value: 0.5),
              ],
            ),
          ),
        ),
      );
      expect(find.byIcon(Icons.hourglass_top), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(
        tester
            .widget<CircularProgressIndicator>(
              glassUnwrap<CircularProgressIndicator>(
                find.byType(CircularProgressIndicator),
              ),
            )
            .value,
        0.5,
      );
    });

    testWidgets('远端下载角标：首个进度回报前不转圈、圆盘有边', (WidgetTester tester) async {
      await tester.pumpWidget(
        _wrap(
          const Row(
            children: <Widget>[
              // 进度态铺满封面（自身撑满父级），给一个封面大小的框。
              SizedBox(
                width: 120,
                height: 180,
                child: RemoteDownloadProgressBadge(
                  progress: null,
                  tooltip: '下载中',
                ),
              ),
              RemoteDownloadFailedBadge(tooltip: '失败'),
            ],
          ),
        ),
      );
      final CircularProgressIndicator ring = tester
          .widget<CircularProgressIndicator>(
            glassUnwrap<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator),
            ),
          );
      expect(ring.value, 0, reason: 'null = 无限转圈，eink 下钉成 0');
      final List<Container> discs = tester
          .widgetList<Container>(find.byType(Container))
          .toList();
      final Iterable<Container> bordered = discs.where(
        (Container c) =>
            c.decoration is BoxDecoration &&
            (c.decoration! as BoxDecoration).border != null,
      );
      expect(bordered.length, 2, reason: '进度盘与失败盘各描一圈边');
    });
  });

  group('分区 tab 条', () {
    const List<LibrarySectionTab<int>> tabs = <LibrarySectionTab<int>>[
      LibrarySectionTab<int>(value: 0, label: '首页'),
      LibrarySectionTab<int>(value: 1, label: '系列'),
      LibrarySectionTab<int>(value: 2, label: '全部视频'),
      LibrarySectionTab<int>(value: 3, label: '发现'),
      LibrarySectionTab<int>(value: 4, label: '来源'),
      LibrarySectionTab<int>(value: 5, label: '设置'),
    ];

    testWidgets('自持 controller 的指示条滑动时长归零，尾端渐隐不画渐变', (
      WidgetTester tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(260, 180));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _wrap(
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 240,
              child: FushiSectionTabBar<int>(
                tabs: tabs,
                selected: 0,
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final TabBar bar = tester.widget<TabBar>(
        glassUnwrap<TabBar>(find.byType(TabBar)),
      );
      expect(bar.controller?.animationDuration, Duration.zero);

      final Finder gradientBox = find.byWidgetPredicate(
        (Widget w) =>
            w is DecoratedBox &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).gradient != null,
      );
      expect(gradientBox, findsNothing, reason: '渐变淡出在墨水屏上是抖动带');
    });

    testWidgets('非 eink 主题保留 300ms 滑动与渐隐', (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(260, 180));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _wrap(
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 240,
              child: FushiSectionTabBar<int>(
                tabs: tabs,
                selected: 0,
                onChanged: (_) {},
              ),
            ),
          ),
          eink: false,
        ),
      );
      await tester.pumpAndSettle();
      final TabBar bar = tester.widget<TabBar>(
        glassUnwrap<TabBar>(find.byType(TabBar)),
      );
      expect(bar.controller?.animationDuration, kTabScrollDuration);
    });
  });

  group('页面级源码守卫（需要 AppModel 的页面装不进 widget 测试）', () {
    String read(String path) => File(path).readAsStringSync();

    test('首页 dashboard：分区卡描边、封面进度条实心轨道、书封面不淡入', () {
      final String src = read(
        'lib/src/pages/implementations/home_dashboard_page.dart',
      );
      expect(src, contains('Widget _sectionCard('));
      expect(
        RegExp(
          r'Widget _sectionCard\([\s\S]*?isEinkTheme\(context\)',
        ).hasMatch(src),
        isTrue,
        reason: '分区卡的 group 面层塌成底色后必须描边',
      );
      expect(src, contains('Widget _bookCoverImage('));
      expect(
        'FadeInImage('.allMatches(src).length,
        1,
        reason: '书封面只能经 _bookCoverImage 淡入（eink 下它换成直出的 Image）',
      );
      // 封面进度条的 eink 实心轨道收进共享的 CoverProgressStrip（书架 / 视频库
      // 同用）：首页「继续」剧照卡（2026-10-31 起在共享「继续」组件里）必须走它，
      // 组件里轨道在 eink 下换成页面底色。
      expect(
        read('lib/src/utils/components/fushi_continue_hero.dart'),
        contains('CoverProgressStrip('),
      );
      expect(
        RegExp(
          r'class CoverProgressStrip[\s\S]*?backgroundColor: eink\s*\?\s*tokens\.surfaces\.page',
        ).hasMatch(read('lib/src/utils/components/shelf_card_widgets.dart')),
        isTrue,
      );
    });

    test('学习热力图：eink 用尺寸而非 alpha 编码等级', () {
      final String src = read(
        'lib/src/utils/components/stat_contribution_heatmap.dart',
      );
      expect(src, contains('_einkInset'));
      expect(src, contains('if (eink && level > 0) return baseColor;'));
      expect(src, contains('old.eink != eink'));
    });

    test('视频页：筛选 chip 激活态反色、封面进度条实心轨道、衬底描边', () {
      final String src = read(
        'lib/src/pages/implementations/home_video_page.dart',
      );
      // 视频页的筛选维度收在「筛选」面板里（showLibraryFilterPanel，与游戏库同
      // 一个），页头下只列生效中的条件，用库页共用的 LibraryActiveFilterChip
      // （内部是公共 FushiTagChip）；必须仍走共用件，换回私有 chip 时这里要报。
      // 行内常驻的 LibraryFilterChip 筛选胶囊只属于已删的隐藏 Cupertino 版面，
      // 视频页不再有；它的墨水屏反色仍由下面的 library_filter_dropdown 断言守着
      // （书架 / 发现页等还在用）。
      expect(src, contains('LibraryActiveFilterChip('));
      expect(src, contains('showLibraryFilterPanel('));
      expect(
        src,
        isNot(contains('LibraryFilterChip(')),
        reason: '视频页不另起行内筛选胶囊',
      );
      expect(
        read('lib/src/pages/implementations/library_filter_panel.dart'),
        matches(
          RegExp(r'class LibraryActiveFilterChip[\s\S]*?return FushiTagChip\('),
        ),
      );
      expect(
        read('lib/src/pages/implementations/library_filter_dropdown.dart'),
        // eink 分支拆成独立的 _buildEink：激活态反色填充前景色。
        allOf(
          contains('if (eink) return _buildEink(context, colors);'),
          contains('color: active ? colors.onSurface : null'),
        ),
      );
      // 2026-10-25 材质定版：进度条从封面底边挪到封面下的文字块
      // （ShelfCardMeta），横排卡与墙卡共用 _videoCardMeta；eink 下轨道换页面
      // 底色 + 描边、填充换前景色（组件内）。
      expect(
        'CoverProgressStrip('.allMatches(src).length,
        0,
        reason: '封面上不再压进度条',
      );
      expect(src, contains('ShelfCardMeta('));
      expect(
        RegExp(
          r'class ShelfCardMeta[\s\S]*?final Color track = eink\s*\?\s*cs\.surface',
        ).hasMatch(read('lib/src/utils/components/shelf_cover_material.dart')),
        isTrue,
      );
      expect(
        RegExp(
          r'Widget _coverBacking\([\s\S]*?isEinkTheme\(context\)',
        ).hasMatch(src),
        isTrue,
      );
    });

    test('底部迷你条：顶线切分 + 不定态归零', () {
      final String pack = read(
        'lib/src/onboarding/recommended_pack_download_mini_bar.dart',
      );
      expect(
        pack,
        contains('Border(top: BorderSide(color: tokens.surfaces.outline))'),
      );
      expect(pack, contains('einkSafeProgressValue('));
      // 「正在听书」条与音乐条共用 FushiNowPlayingBar：墨水屏下描一圈 outline。
      final String listen = read(
        'lib/src/utils/components/fushi_now_playing_bar.dart',
      );
      expect(
        listen,
        contains('side: BorderSide(color: theme.colorScheme.outline)'),
      );
      final String sync = read('lib/src/sync/sync_progress_banner.dart');
      // 常规同步与复习同步两条进度共用一个 _bar(fraction:)，墨水屏归零在那一处。
      expect(sync, contains('einkSafeProgressValue(context, fraction)'));
    });
  });
}

/// MD3 悬浮导航（底部胶囊 / 侧轨面板）表面 Material 的描边色；没有描边返回 null。
Color? _floatingNavOutline(WidgetTester tester) {
  final Iterable<Material> surfaces = tester.widgetList<Material>(
    find.descendant(
      of: find.byKey(fushiMaterialNavKey),
      matching: find.byWidgetPredicate(
        (Widget w) =>
            w is Material &&
            w.shape is RoundedRectangleBorder &&
            (w.shape! as RoundedRectangleBorder).side != BorderSide.none,
      ),
    ),
  );
  if (surfaces.isEmpty) return null;
  final Material surface = surfaces.first;
  expect(surface.elevation, 0, reason: 'eink 不画阴影');
  return (surface.shape! as RoundedRectangleBorder).side.color;
}
