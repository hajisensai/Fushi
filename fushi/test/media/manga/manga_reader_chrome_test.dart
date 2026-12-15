import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/reader/page/manga_selection_dispatch.dart'
    show mangaSelectionRectFromPayload;
import 'package:fushi/src/media/manga/reader/manga_reader_chrome.dart';
import 'package:fushi/src/reader/reader_selection_data.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart'
    show
        FushiFloatingTopBar,
        FushiToolbarFab,
        FushiToolbarItem,
        kFushiFloatingToolbarExtent;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart'
    show FushiMotion;
import 'package:fushi/src/utils/fushi_icons.dart';

void main() {
  group('mangaChromeTopInset', () {
    test('悬浮 / 界面隐藏 → 0；固定且可见 → 状态栏 + 栏高', () {
      expect(
        mangaChromeTopInset(
          floating: true,
          chromeVisible: true,
          statusBarInset: 24,
        ),
        0,
      );
      expect(
        mangaChromeTopInset(
          floating: false,
          chromeVisible: false,
          statusBarInset: 24,
        ),
        0,
      );
      expect(
        mangaChromeTopInset(
          floating: false,
          chromeVisible: true,
          statusBarInset: 24,
        ),
        24 + kMangaChromeBarHeight,
      );
    });
  });

  // 反馈 Yh8ukM6J_i：悬浮态下滚动收起曾把 M 键的持久隐藏置 false，中央点击
  // （_toggleFloatingChrome 在 chromeVisible 为 false 时 no-op）再也唤不出底栏。
  group('mangaScrollHideEffect', () {
    test('悬浮态：往下滚只收临时底栏，往上滚不动；绝不切持久隐藏', () {
      for (final bool visible in <bool>[true, false]) {
        expect(
          mangaScrollHideEffect(
            floating: true,
            chromeVisible: visible,
            hide: true,
          ),
          MangaScrollHideEffect.hideTransient,
        );
        expect(
          mangaScrollHideEffect(
            floating: true,
            chromeVisible: visible,
            hide: false,
          ),
          MangaScrollHideEffect.none,
        );
      }
    });

    test('固定态：往下滚隐藏、往上滚显示，已在目标状态不动', () {
      expect(
        mangaScrollHideEffect(floating: false, chromeVisible: true, hide: true),
        MangaScrollHideEffect.togglePersistent,
      );
      expect(
        mangaScrollHideEffect(
          floating: false,
          chromeVisible: false,
          hide: false,
        ),
        MangaScrollHideEffect.togglePersistent,
      );
      expect(
        mangaScrollHideEffect(
          floating: false,
          chromeVisible: false,
          hide: true,
        ),
        MangaScrollHideEffect.none,
      );
      expect(
        mangaScrollHideEffect(
          floating: false,
          chromeVisible: true,
          hide: false,
        ),
        MangaScrollHideEffect.none,
      );
    });
  });

  group('mangaChromeBarPainted', () {
    test('固定态只看 chromeVisible；悬浮态还要 transientVisible', () {
      expect(
        mangaChromeBarPainted(
          floating: false,
          chromeVisible: true,
          transientVisible: false,
          contentReady: true,
        ),
        isTrue,
      );
      expect(
        mangaChromeBarPainted(
          floating: true,
          chromeVisible: true,
          transientVisible: false,
          contentReady: true,
        ),
        isFalse,
      );
      expect(
        mangaChromeBarPainted(
          floating: true,
          chromeVisible: true,
          transientVisible: true,
          contentReady: true,
        ),
        isTrue,
      );
      // 没有正文（加载失败 / 未下载）：悬浮态也无条件画——没有 WebView 就没有
      // 中央点击这条唤出通道，返回键收起就是 iOS 死锁。
      expect(
        mangaChromeBarPainted(
          floating: true,
          chromeVisible: true,
          transientVisible: false,
          contentReady: false,
        ),
        isTrue,
      );
      // M 键隐藏界面：两种形态都不画（悬浮唤出态也压不过用户意图）。
      expect(
        mangaChromeBarPainted(
          floating: true,
          chromeVisible: false,
          transientVisible: true,
          contentReady: true,
        ),
        isFalse,
      );
    });
  });

  group('mangaSelectionRectFromPayload', () {
    test('固定态 WebView 让位后选区矩形整体下移 viewportOrigin', () {
      final ReaderSelectionData data = ReaderSelectionData.fromJson(
        <String, dynamic>{
          'text': 'x',
          'sentence': 'x',
          'rect': <String, dynamic>{
            'x': 10.0,
            'y': 20.0,
            'width': 30.0,
            'height': 40.0,
          },
        },
      );
      expect(
        mangaSelectionRectFromPayload(
          data,
          fallbackScreen: const Size(800, 600),
          viewportOrigin: const Offset(0, 72),
        ),
        const Rect.fromLTWH(10, 92, 30, 40),
      );
      // 无 rect 的兜底：WebView 中心再加偏移。
      final ReaderSelectionData noRect = ReaderSelectionData.fromJson(
        <String, dynamic>{'text': 'x', 'sentence': 'x'},
      );
      expect(
        mangaSelectionRectFromPayload(
          noRect,
          fallbackScreen: const Size(800, 528),
          viewportOrigin: const Offset(0, 72),
        ).center,
        const Offset(400, 264 + 72),
      );
    });
  });

  // ── 2026-10 M3E 悬浮工具栏（与小说阅读器统一）────────────────────────────

  /// 与 manga_fushi_page._chromeActionGroups 同形的动作表（书架在线条目、spread
  /// 模式、桌面全屏可用）。
  List<List<MangaChromeAction>> pageLikeGroups({
    VoidCallback? onChapters,
    VoidCallback? onQuick,
    VoidCallback? onStart,
    VoidCallback? onHide,
    bool ocrRunning = false,
  }) {
    void noop() {}
    return <List<MangaChromeAction>>[
      <MangaChromeAction>[
        MangaChromeAction(
          key: const ValueKey<String>('chapters'),
          icon: Icons.list_alt_outlined,
          label: '章节',
          priority: 8,
          onPressed: onChapters ?? noop,
        ),
        MangaChromeAction(
          key: const ValueKey<String>('grid'),
          icon: Icons.grid_view_rounded,
          label: '页面一览',
          priority: 4,
          onPressed: noop,
        ),
      ],
      <MangaChromeAction>[
        MangaChromeAction(
          key: const ValueKey<String>('mode'),
          icon: Icons.auto_stories_outlined,
          label: '阅读模式',
          priority: 6,
          onPressed: noop,
        ),
        MangaChromeAction(
          key: const ValueKey<String>('spread'),
          icon: Icons.auto_awesome_motion_outlined,
          label: '双页',
          priority: 3,
          onPressed: noop,
        ),
        MangaChromeAction(
          key: const ValueKey<String>('direction'),
          icon: Icons.arrow_back,
          label: '从右到左',
          priority: 2,
          onPressed: noop,
        ),
      ],
      <MangaChromeAction>[
        MangaChromeAction(
          key: const ValueKey<String>('quick'),
          icon: Icons.tune_rounded,
          label: '快捷设置',
          priority: 10,
          onPressed: onQuick ?? noop,
        ),
      ],
      <MangaChromeAction>[
        if (ocrRunning)
          MangaChromeAction(
            key: const ValueKey<String>('cancel'),
            icon: Icons.stop_circle_outlined,
            label: '取消',
            slot: MangaChromeSlot.top,
            priority: 9,
            onPressed: noop,
          ),
        MangaChromeAction(
          key: const ValueKey<String>('fullscreen'),
          icon: Icons.fullscreen_rounded,
          label: '全屏',
          slot: MangaChromeSlot.top,
          priority: 7,
          onPressed: noop,
        ),
        MangaChromeAction(
          key: const ValueKey<String>('start'),
          icon: Icons.last_page,
          label: '回到开头',
          slot: MangaChromeSlot.top,
          priority: 1,
          onPressed: onStart ?? noop,
        ),
        MangaChromeAction(
          key: const ValueKey<String>('hide'),
          icon: Icons.visibility_off_outlined,
          label: '隐藏界面',
          slot: MangaChromeSlot.top,
          active: true,
          onPressed: onHide ?? noop,
        ),
      ],
    ];
  }

  List<Object?> keysOf(Iterable<MangaChromeAction> actions) => <Object?>[
    for (final MangaChromeAction a in actions)
      (a.key! as ValueKey<String>).value,
  ];

  group('planMangaChrome（底部工具栏 / 右上角动作）', () {
    test('桌面宽屏：工具栏动作全在工具栏；右上角 = 顶栏动作按优先级从高到低', () {
      final MangaChromePlan plan = planMangaChrome(
        width: 1600,
        groups: pageLikeGroups(),
        hasFab: true,
      );
      expect(plan.toolbar.map(keysOf).toList(), <List<Object?>>[
        <Object?>['chapters', 'grid'],
        <Object?>['mode', 'spread', 'direction'],
        <Object?>['quick'],
      ]);
      expect(keysOf(plan.top), <Object?>['fullscreen', 'start', 'hide']);
    });

    test('400dp 手机：纯图标工具栏放不下时按优先级从低到高降到右上角', () {
      final MangaChromePlan plan = planMangaChrome(
        width: 400,
        groups: pageLikeGroups(),
        hasFab: true,
      );
      final List<Object?> kept = <Object?>[
        for (final List<MangaChromeAction> g in plan.toolbar) ...keysOf(g),
      ];
      // 快捷设置 / 章节 / 阅读模式（高优先级）必须留在拇指区。
      expect(kept, containsAll(<Object?>['quick', 'chapters', 'mode']));
      // 翻页方向优先级最低，最先降级；纯图标 48dp 下只需降这一颗。
      expect(kept, isNot(contains('direction')));
      expect(kept, hasLength(5));
      // 降下来的按优先级混排进右上角（方向 2 排在全屏 7 之后、回到开头 1 之前）。
      expect(keysOf(plan.top), <Object?>[
        'fullscreen',
        'direction',
        'start',
        'hide',
      ]);
      // 留下的部分（含 FAB）确实放得下。
      expect(
        mangaToolbarWidth(groups: plan.toolbar, hasFab: true),
        lessThanOrEqualTo(400 - 2 * kMangaChromeEdgeInset),
      );
    });

    test('越窄降得越多，但每档都放得下；动作一个不少；极窄也不抛', () {
      for (final double width in <double>[1024, 720, 600, 480, 412, 360, 320]) {
        final MangaChromePlan plan = planMangaChrome(
          width: width,
          groups: pageLikeGroups(),
          hasFab: true,
        );
        final double available = (width - 2 * kMangaChromeEdgeInset).clamp(
          0,
          kMangaChromeBottomMaxWidth,
        );
        expect(
          mangaToolbarWidth(groups: plan.toolbar, hasFab: true),
          lessThanOrEqualTo(available),
          reason: '$width dp 下工具栏不得溢出',
        );
        final int total =
            plan.toolbar.fold<int>(
              0,
              (int n, List<MangaChromeAction> g) => n + g.length,
            ) +
            plan.top.length;
        expect(total, 9, reason: '$width dp：动作一个不少（不删功能）');
        final List<int> priorities = <int>[
          for (final MangaChromeAction a in plan.top) a.priority,
        ];
        expect(
          priorities,
          orderedEquals(
            List<int>.of(priorities)..sort((int a, int b) => b - a),
          ),
          reason: '$width dp：右上角按优先级从高到低排',
        );
      }
      expect(
        () => planMangaChrome(width: 0, groups: pageLikeGroups(), hasFab: true),
        returnsNormally,
      );
    });

    test('整卷 OCR 运行中：取消钮排在右上角最前（最后才收）', () {
      final MangaChromePlan plan = planMangaChrome(
        width: 360,
        groups: pageLikeGroups(ocrRunning: true),
        hasFab: true,
      );
      expect(keysOf(plan.top).first, 'cancel');
      expect(keysOf(plan.top), containsAll(<Object?>['cancel', 'fullscreen']));
    });
  });

  Widget chromeHost({
    required double width,
    double textScale = 1,
    VoidCallback? onTitle,
    VoidCallback? onChapters,
    VoidCallback? onQuick,
    VoidCallback? onStart,
    VoidCallback? onHide,
    ValueChanged<int>? onCommitted,
  }) {
    final ValueNotifier<int> page = ValueNotifier<int>(4);
    final MangaChromePlan plan = planMangaChrome(
      width: width,
      groups: pageLikeGroups(
        onChapters: onChapters,
        onQuick: onQuick,
        onStart: onStart,
        onHide: onHide,
      ),
      hasFab: true,
    );
    return MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: Size(width, 900),
          padding: const EdgeInsets.only(top: 20),
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(
          body: Stack(
            children: <Widget>[
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: MangaReaderTopBar(
                  key: const ValueKey<String>('top'),
                  title: '第12話 夜明けの約束 そして長い長い副題',
                  subtitle: '星降る街の図書館',
                  floating: true,
                  backTooltip: 'back',
                  onBack: () {},
                  onTitleTap: onTitle ?? () {},
                  status: const MangaChromeStatusChip(
                    key: ValueKey<String>('chip'),
                    text: '分镜 3',
                  ),
                  actions: plan.top,
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: MangaReaderBottomChrome(
                  slider: ExcludeFocus(
                    child: MangaReaderBottomBar(
                      pageCount: 40,
                      pageListenable: page,
                      currentPage: () => page.value,
                      rtl: true,
                      onPageCommitted: onCommitted ?? (_) {},
                      onPageTap: () {},
                    ),
                  ),
                  toolbar: MangaReaderToolbar(
                    groups: plan.toolbar,
                    fab: FushiToolbarFab(
                      key: const ValueKey<String>('fab'),
                      icon: Icons.highlight_alt,
                      tooltip: 'OCR',
                      rounded: true,
                      morphing: true,
                      onPressed: () {},
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void setSize(WidgetTester tester, double width) {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  group('MangaReaderTopBar（悬浮胶囊）', () {
    // 顶栏右侧动作胶囊（底部工具栏也是同一个组件、同一个键，按顶栏子树找）。
    Finder topActionPill() => find.descendant(
      of: find.byKey(const ValueKey<String>('top')),
      matching: find.byKey(const ValueKey<String>('fushi_floating_toolbar')),
    );
    const ValueKey<String> titlePillKey = ValueKey<String>(
      'fushi_floating_top_bar_title',
    );

    testWidgets('与小说阅读器同一条顶栏组件（反馈 -JpWlEuH5N）；标题胶囊垫底', (
      WidgetTester tester,
    ) async {
      setSize(tester, 1600);
      await tester.pumpWidget(chromeHost(width: 1600));
      final FushiFloatingTopBar bar = tester.widget<FushiFloatingTopBar>(
        find.descendant(
          of: find.byKey(const ValueKey<String>('top')),
          matching: find.byType(FushiFloatingTopBar),
        ),
      );
      expect(bar.titleBacking, isTrue, reason: '顶栏压在页图上，标题必须垫底');
      expect(bar.overflowKey, kMangaChromeOverflowKey);
      expect(bar.titleTrailing, isNotNull, reason: '分镜状态胶囊挂在标题胶囊尾部');
      expect(
        bar.leading.single.key,
        const ValueKey<String>('manga_reader_back_button'),
      );
    });

    testWidgets('桌面宽屏：顶栏与小说一样铺满全宽，只留左右边距（反馈 se4AshgQ7s）', (
      WidgetTester tester,
    ) async {
      const double width = 1707;
      setSize(tester, width);
      await tester.pumpWidget(chromeHost(width: width));
      final Rect bar = tester.getRect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('top')),
          matching: find.byType(FushiFloatingTopBar),
        ),
      );
      expect(bar.left, kMangaChromeEdgeInset, reason: '不限宽居中');
      expect(bar.right, width - kMangaChromeEdgeInset);
      final Rect back = tester.getRect(
        find.byKey(const ValueKey<String>('manga_reader_back_button')),
      );
      final Rect action = tester.getRect(topActionPill());
      expect(back.left, lessThan(kMangaChromeEdgeInset + 8), reason: '返回贴左');
      expect(
        action.right,
        greaterThan(width - kMangaChromeEdgeInset - 8),
        reason: '动作胶囊贴右',
      );
    });

    testWidgets('返回 / 标题 / 动作三块独立胶囊；栏高与让位量同源；点标题 = 导航', (
      WidgetTester tester,
    ) async {
      setSize(tester, 1600);
      int titleTaps = 0;
      await tester.pumpWidget(
        chromeHost(width: 1600, onTitle: () => titleTaps++),
      );
      expect(
        find.byKey(const ValueKey<String>('manga_reader_back_button')),
        findsOneWidget,
      );
      expect(find.byKey(titlePillKey), findsOneWidget);
      expect(topActionPill(), findsOneWidget);
      final Rect back = tester.getRect(
        find.byKey(const ValueKey<String>('manga_reader_back_button')),
      );
      final Rect title = tester.getRect(find.byKey(titlePillKey));
      final Rect action = tester.getRect(topActionPill());
      expect(back.right, lessThan(title.left), reason: '胶囊之间留缝，正文露出来');
      expect(title.right, lessThan(action.left));
      expect(
        find.descendant(
          of: find.byKey(titlePillKey),
          matching: find.byKey(const ValueKey<String>('chip')),
        ),
        findsOneWidget,
        reason: '状态件在标题胶囊里',
      );
      expect(
        tester.getSize(find.byKey(const ValueKey<String>('top'))).height,
        20 + kMangaChromeBarHeight,
      );
      await tester.tap(find.byKey(titlePillKey));
      expect(titleTaps, 1);
    });

    for (final double width in <double>[1200, 1600]) {
      testWidgets('$width 宽：右上角动作默认全部平铺，不画「⋯」，点按生效', (
        WidgetTester tester,
      ) async {
        setSize(tester, width);
        int starts = 0;
        await tester.pumpWidget(
          chromeHost(width: width, onStart: () => starts++),
        );
        expect(
          find.byKey(const ValueKey<String>('manga_chrome_overflow')),
          findsNothing,
          reason: '空间够时不收起',
        );
        final Rect pill = tester.getRect(topActionPill());
        for (final String k in <String>['fullscreen', 'start', 'hide']) {
          final Finder f = find.byKey(ValueKey<String>(k));
          expect(f, findsOneWidget, reason: '$k 平铺在右上角');
          expect(pill.contains(tester.getCenter(f)), isTrue, reason: k);
        }
        // 平铺顺序 = 优先级从高到低（最常用的在最左、最后才收）。
        expect(
          tester.getCenter(find.byKey(const ValueKey<String>('fullscreen'))).dx,
          lessThan(
            tester.getCenter(find.byKey(const ValueKey<String>('start'))).dx,
          ),
        );
        await tester.tap(find.byKey(const ValueKey<String>('start')));
        expect(starts, 1);
      });
    }

    testWidgets('400 宽：放不下的按优先级收进「⋯」，菜单里能触发；开关项带勾', (
      WidgetTester tester,
    ) async {
      setSize(tester, 400);
      int starts = 0;
      int hides = 0;
      await tester.pumpWidget(
        chromeHost(width: 400, onStart: () => starts++, onHide: () => hides++),
      );
      expect(tester.takeException(), isNull);
      // 400dp：与小说顶栏同一套测宽（MD3 胶囊整行按 kFushiFloatingCapsuleScale
      // 缩、标题带状态件按保底 160 预留）→ 平铺优先级最高的两颗 + ⋯。
      for (final String k in <String>['fullscreen', 'direction']) {
        expect(find.byKey(ValueKey<String>(k)), findsOneWidget, reason: k);
      }
      for (final String k in <String>['start', 'hide']) {
        expect(
          find.byKey(ValueKey<String>(k)),
          findsNothing,
          reason: '$k 收进 ⋯',
        );
      }
      final Finder overflow = find.byKey(kMangaChromeOverflowKey);
      expect(overflow, findsOneWidget);
      final Rect action = tester.getRect(topActionPill());
      expect(action.right, lessThanOrEqualTo(400));
      await tester.tap(overflow);
      await tester.pumpAndSettle();
      final List<Object?> items = <Object?>[
        for (final PopupMenuItem<FushiToolbarItem> item
            in tester.widgetList<PopupMenuItem<FushiToolbarItem>>(
              find.byType(PopupMenuItem<FushiToolbarItem>),
            ))
          (item.value!.key! as ValueKey<String>).value,
      ];
      expect(items, <Object?>['start', 'hide']);
      expect(find.byIcon(FushiIcons.check), findsOneWidget, reason: '开关项带勾');
      await tester.tap(find.byKey(const ValueKey<String>('start_menu_item')));
      await tester.pumpAndSettle();
      expect(starts, 1, reason: '「⋯」菜单项能触发动作');
      await tester.tap(overflow);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('hide_menu_item')));
      await tester.pumpAndSettle();
      expect(hides, 1);
    });

    testWidgets('窗口缩放：窄 → 宽展开、宽 → 窄收起', (WidgetTester tester) async {
      Future<void> pumpAt(double width) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        await tester.pumpWidget(chromeHost(width: width));
      }

      addTearDown(tester.view.reset);
      final Finder overflow = find.byKey(
        const ValueKey<String>('manga_chrome_overflow'),
      );
      await pumpAt(400);
      expect(overflow, findsOneWidget);
      await pumpAt(1600);
      expect(overflow, findsNothing, reason: '拉宽后默认展开');
      await pumpAt(400);
      expect(overflow, findsOneWidget, reason: '缩窄后放不下再收起');
    });

    for (final double scale in <double>[1.0, 1.3, 2.0]) {
      testWidgets('412dp × 字号 $scale：标题胶囊不压动作胶囊，无溢出', (
        WidgetTester tester,
      ) async {
        setSize(tester, 412);
        await tester.pumpWidget(chromeHost(width: 412, textScale: scale));
        expect(tester.takeException(), isNull);
        final Rect title = tester.getRect(find.byKey(titlePillKey));
        final Rect action = tester.getRect(topActionPill());
        expect(title.right, lessThanOrEqualTo(action.left));
        expect(action.right, lessThanOrEqualTo(412));
        final RenderParagraph p = tester.renderObject<RenderParagraph>(
          find.byKey(
            const ValueKey<String>('fushi_floating_top_bar_title_text'),
          ),
        );
        expect(p.size.width, greaterThan(0));
      });
    }
  });

  group('底部悬浮工具栏（纯图标）', () {
    for (final double width in <double>[420, 1600]) {
      testWidgets('$width 宽：无文字，tooltip + 语义名 = 原文案，命中区 ≥ 48，点按生效', (
        WidgetTester tester,
      ) async {
        setSize(tester, width);
        final SemanticsHandle semantics = tester.ensureSemantics();
        int quick = 0;
        int chapters = 0;
        await tester.pumpWidget(
          chromeHost(
            width: width,
            onQuick: () => quick++,
            onChapters: () => chapters++,
          ),
        );
        final Finder toolbar = find.byKey(
          const ValueKey<String>('manga_reader_toolbar'),
        );
        expect(toolbar, findsOneWidget);
        for (final (String key, String label) in <(String, String)>[
          ('chapters', '章节'),
          ('grid', '页面一览'),
          ('mode', '阅读模式'),
          ('quick', '快捷设置'),
        ]) {
          final Finder button = find.byKey(ValueKey<String>(key));
          expect(
            find.descendant(of: toolbar, matching: button),
            findsOneWidget,
            reason: key,
          );
          expect(
            find.descendant(of: toolbar, matching: find.text(label)),
            findsNothing,
            reason: '$key：底栏不画文字',
          );
          expect(
            find.byTooltip(label),
            findsOneWidget,
            reason: '$key：名称进 tooltip',
          );
          expect(
            find.descendant(
              of: toolbar,
              matching: find.bySemanticsLabel(label),
            ),
            findsWidgets,
            reason: '$key：无障碍名 = 原文案',
          );
          final Size size = tester.getSize(button);
          expect(size.width, greaterThanOrEqualTo(48), reason: key);
          expect(size.height, greaterThanOrEqualTo(48), reason: key);
        }
        // 纯图标浮动工具栏：没有组间竖分隔线（1 宽的 ColoredBox）。
        expect(
          find.descendant(
            of: toolbar,
            matching: find.byWidgetPredicate(
              (Widget w) =>
                  w is SizedBox && w.width == 1 && w.child is ColoredBox,
            ),
          ),
          findsNothing,
        );
        expect(
          tester
              .getSize(
                find.descendant(
                  of: toolbar,
                  matching: find.byKey(
                    const ValueKey<String>('fushi_floating_toolbar'),
                  ),
                ),
              )
              .height,
          kFushiFloatingToolbarExtent,
        );
        await tester.tap(find.byKey(const ValueKey<String>('quick')));
        await tester.tap(find.byKey(const ValueKey<String>('chapters')));
        expect(quick, 1);
        expect(chapters, 1);
        semantics.dispose();
      });
    }

    testWidgets('手机：FAB 配在工具栏旁；页码滑块胶囊在工具栏上方', (WidgetTester tester) async {
      setSize(tester, 420);
      await tester.pumpWidget(chromeHost(width: 420));
      final Rect slider = tester.getRect(
        find.byKey(const ValueKey<String>('manga_reader_slider_pill')),
      );
      final Rect toolbar = tester.getRect(
        find.byKey(const ValueKey<String>('manga_reader_toolbar')),
      );
      final Rect fab = tester.getRect(
        find.byKey(const ValueKey<String>('fab')),
      );
      expect(slider.bottom, lessThanOrEqualTo(toolbar.top));
      expect(fab.left, greaterThan(toolbar.right), reason: 'FAB 配在工具栏旁');
      expect(toolbar.left, greaterThanOrEqualTo(kMangaChromeEdgeInset));
      expect(fab.right, lessThanOrEqualTo(420 - kMangaChromeEdgeInset + 0.5));
    });

    testWidgets('页码滑块可用：拖动松手提交一次', (WidgetTester tester) async {
      setSize(tester, 1600);
      final List<int> committed = <int>[];
      await tester.pumpWidget(
        chromeHost(width: 1600, onCommitted: committed.add),
      );
      final Finder slider = find.byKey(
        const ValueKey<String>('manga_page_slider'),
      );
      expect(slider, findsOneWidget);
      await tester.drag(slider, const Offset(-200, 0));
      await tester.pumpAndSettle();
      expect(committed, hasLength(1));
      // RTL：往物理左拖 = 往后翻。
      expect(committed.single, greaterThan(4));
    });

    testWidgets('焦点可遍历：Tab 走遍顶栏与工具栏按钮和 FAB，滑块不进遍历；Enter 触发', (
      WidgetTester tester,
    ) async {
      // 400dp：右上角有「⋯」，同时验证它也在焦点遍历里。
      setSize(tester, 400);
      int quick = 0;
      await tester.pumpWidget(chromeHost(width: 400, onQuick: () => quick++));
      final Set<String> visited = <String>{};
      bool sliderFocused = false;
      for (int i = 0; i < 30; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final BuildContext? ctx = FocusManager.instance.primaryFocus?.context;
        if (ctx == null) continue;
        if (ctx.findAncestorWidgetOfExactType<Slider>() != null) {
          sliderFocused = true;
        }
        final Set<String> here = <String>{};
        if (ctx.widget.key case final ValueKey<String> k) here.add(k.value);
        ctx.visitAncestorElements((Element e) {
          if (e.widget.key case final ValueKey<String> k) here.add(k.value);
          return true;
        });
        visited.addAll(here);
        if (here.contains('quick') && quick == 0) {
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
        }
      }
      expect(sliderFocused, isFalse, reason: '滑块拿焦点会吃掉翻页方向键');
      expect(
        visited,
        containsAll(<String>[
          'manga_reader_back_button',
          'fushi_floating_top_bar_title',
          'manga_chrome_overflow',
          'fullscreen',
          'chapters',
          'mode',
          'quick',
          'fab',
        ]),
      );
      expect(quick, 1, reason: '焦点到工具栏按钮上按 Enter 触发');
    });
  });

  group('MangaChromeReveal（弹簧显隐）', () {
    Widget reveal(bool visible, {bool reduceMotion = false}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: MangaChromeReveal(
          visible: visible,
          child: const SizedBox(
            key: ValueKey<String>('bar'),
            width: 100,
            height: 40,
          ),
        ),
      ),
    );

    testWidgets('隐藏：弹簧播完才卸载，途中不吃指针；再显示弹回', (WidgetTester tester) async {
      await tester.pumpWidget(reveal(true));
      expect(find.byKey(const ValueKey<String>('bar')), findsOneWidget);
      await tester.pumpWidget(reveal(false));
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        find.byKey(const ValueKey<String>('bar')),
        findsOneWidget,
        reason: '退场途中仍在画',
      );
      expect(
        tester
            .widget<IgnorePointer>(
              find
                  .ancestor(
                    of: find.byKey(const ValueKey<String>('bar')),
                    matching: find.byType(IgnorePointer),
                  )
                  .first,
            )
            .ignoring,
        isTrue,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('bar')), findsNothing);
      await tester.pumpWidget(reveal(true));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('bar')), findsOneWidget);
    });

    testWidgets('减弱动态效果：瞬间到位', (WidgetTester tester) async {
      await tester.pumpWidget(reveal(true, reduceMotion: true));
      await tester.pumpWidget(reveal(false, reduceMotion: true));
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('bar')), findsNothing);
    });
  });

  // 反馈 IpdWk54b_G：进度浮标可贴边 / 隐藏；报错是独立部件，不依附进度浮标。
  group('OCR 进度浮标 / 报错提示', () {
    Widget host(Widget child) => MaterialApp(
      home: Scaffold(
        body: Align(alignment: Alignment.topRight, child: child),
      ),
    );

    testWidgets('完整形态：显示完整读数', (WidgetTester tester) async {
      await tester.pumpWidget(
        host(
          const MangaOcrProgressBadge(
            text: 'OCR 12/40 · DirectML',
            shortText: '12/40',
            progress: 0.3,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('OCR 12/40 · DirectML'), findsOneWidget);
      expect(find.text('12/40'), findsNothing);
    });

    testWidgets('贴边形态：只画短读数，完整读数进语义；右侧圆角推出框外剪掉', (WidgetTester tester) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        host(
          const MangaOcrProgressBadge(
            text: 'OCR 12/40 · DirectML',
            shortText: '12/40',
            progress: 0.3,
            docked: true,
          ),
        ),
      );
      await tester.pump();
      expect(find.text('12/40'), findsOneWidget);
      expect(find.text('OCR 12/40 · DirectML'), findsNothing);
      expect(find.bySemanticsLabel('OCR 12/40 · DirectML'), findsOneWidget);
      final Finder clip = find.descendant(
        of: find.byType(MangaOcrProgressBadge),
        matching: find.byType(ClipRect),
      );
      expect(clip, findsOneWidget);
      final Rect clipRect = tester.getRect(clip);
      expect(clipRect.right, 800, reason: '贴屏幕右缘');
      final Rect textRect = tester.getRect(find.text('12/40'));
      expect(textRect.right, lessThanOrEqualTo(clipRect.right));
      final Rect pill = tester.getRect(
        find.descendant(of: clip, matching: find.byType(DecoratedBox)).first,
      );
      expect(
        pill.right,
        moreOrLessEquals(clipRect.right + kMangaOcrDockedTuck),
        reason: '胶囊右侧圆角整段落在屏幕外',
      );
      semantics.dispose();
    });

    // 浮标 busy 时加载指示一直在转，pumpAndSettle 等不到静止：拉出 / 收回只按
    // AnimatedSize 的时长（FushiMotion.short）推进到位。
    Future<void> settleSize(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(FushiMotion.short * 2);
    }

    testWidgets('贴边形态：点一下拉出完整胶囊，3 秒后收回；再点一下也收回', (WidgetTester tester) async {
      await tester.pumpWidget(
        host(
          const MangaOcrProgressBadge(
            text: 'OCR 12/40 · DirectML',
            shortText: '12/40',
            progress: 0.3,
            docked: true,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('12/40'));
      await settleSize(tester);
      expect(find.text('OCR 12/40 · DirectML'), findsOneWidget);
      await tester.pump(kMangaOcrDockedPeekDuration);
      await settleSize(tester);
      expect(find.text('OCR 12/40 · DirectML'), findsNothing);
      expect(find.text('12/40'), findsOneWidget);
      await tester.tap(find.text('12/40'));
      await settleSize(tester);
      await tester.tap(find.text('OCR 12/40 · DirectML'));
      await settleSize(tester);
      expect(find.text('OCR 12/40 · DirectML'), findsNothing);
    });

    testWidgets('贴边形态：鼠标悬停拉出，移开收回', (WidgetTester tester) async {
      await tester.pumpWidget(
        host(
          const MangaOcrProgressBadge(
            text: 'OCR 12/40 · DirectML',
            shortText: '12/40',
            docked: true,
          ),
        ),
      );
      await tester.pump();
      final TestGesture mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await mouse.addPointer(location: const Offset(400, 300));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('12/40')));
      await settleSize(tester);
      expect(find.text('OCR 12/40 · DirectML'), findsOneWidget);
      await mouse.moveTo(const Offset(400, 300));
      await settleSize(tester);
      expect(find.text('OCR 12/40 · DirectML'), findsNothing);
    });

    testWidgets('完整形态不吃指针事件（点击穿透）', (WidgetTester tester) async {
      int taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
              child: const Align(
                alignment: Alignment.topRight,
                child: MangaOcrProgressBadge(text: 'OCR 1/2'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('OCR 1/2'));
      expect(taps, 1);
    });

    testWidgets('贴边形态没有短读数：只画加载指示，不画完整读数', (WidgetTester tester) async {
      await tester.pumpWidget(
        host(const MangaOcrProgressBadge(text: 'OCR · Running', docked: true)),
      );
      await tester.pump();
      expect(find.text('OCR · Running'), findsNothing);
      expect(find.byType(MangaOcrProgressBadge), findsOneWidget);
    });

    testWidgets('报错提示是独立部件：两行文案，不是进度浮标', (WidgetTester tester) async {
      await tester.pumpWidget(
        host(const MangaOcrErrorNotice(text: 'No OCR engine available')),
      );
      await tester.pump();
      expect(find.text('No OCR engine available'), findsOneWidget);
      expect(find.byType(MangaOcrProgressBadge), findsNothing);
      expect(
        tester.widget<Text>(find.text('No OCR engine available')).maxLines,
        2,
      );
    });
  });
}
