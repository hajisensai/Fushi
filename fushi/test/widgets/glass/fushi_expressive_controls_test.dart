import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart'
    show RenderParagraph, SemanticsHandle, SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart'
    show GlassButton, GlassSurfaceStyle, GlassToggle;

// M3 Expressive 交互控件共享层（fushi_expressive_controls.dart）的契约：
// ① 尺寸档 / 形状 / toggle / split / FAB / FAB menu / 滑块尺寸 / chip 强调色
//    在 MD3 下按 Compose token 出几何与配色，树里仍是原 Material 控件（老测试的
//    find.byType 照常命中）；
// ② 键盘 Enter 能激活（App 把裸空格中和了），FAB menu Esc 收起；
// ③ 减少动画 / 墨水屏下形变静止（方形按钮仍是静态圆角矩形）；
// ④ Apple 设计系统下同一 API 映射到 Cupertino 形态（toggle = 库 GlassToggle.button
//    胶囊 / 强调色玻璃圆钮 / pull-down 菜单），不出现 Expressive 形变。
void main() {
  late bool Function() originalShaderSupport;
  setUp(() {
    originalShaderSupport = debugShaderFilterSupported;
    debugShaderFilterSupported = () => true;
  });
  tearDown(() => debugShaderFilterSupported = originalShaderSupport);

  ThemeData theme({bool glass = false, bool eink = false}) =>
      buildFushiThemeData(
        scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        textTheme: Typography.material2021().black,
        glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
        glassDesign: glass,
        eink: eink,
      );

  Future<void> pumpHost(
    WidgetTester tester,
    Widget Function(StateSetter setState) builder, {
    bool glass = false,
    bool eink = false,
    bool reduceMotion = false,
    Widget? fab,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: theme(glass: glass, eink: eink),
        // 只改减少动画，保留真实屏幕尺寸：菜单按它算可用高度。
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: reduceMotion),
          child: child!,
        ),
        home: FushiGlassScope(
          child: Scaffold(
            floatingActionButton: fab,
            body: Center(
              child: StatefulBuilder(
                builder: (BuildContext context, StateSetter setState) =>
                    builder(setState),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> pressEnter(WidgetTester tester, FocusNode node) async {
    node.requestFocus();
    await tester.pump();
    expect(node.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
  }

  /// 点按 / 按键只是启动弹簧，ticker 在**下一帧**才记下起点：只泵一次带时长
  /// 的帧时，那一帧恰是首帧（elapsed = 0），弹簧还停在起点。先泵一帧让动画
  /// 开跑，再推进 [ms] 毫秒。
  Future<void> advance(WidgetTester tester, int ms) async {
    await tester.pump();
    await tester.pump(Duration(milliseconds: ms));
  }

  /// 精确终值必须等模拟真正落定：固定推进 600ms 仍可能有余振；
  /// FushiSpring 的 snapToEnd 在 isDone 时才吸附目标。先启动 ticker 再等待，
  /// 保留原始圆角参数，不能靠取整隐藏落定后的残差（BUG-3056）。
  Future<void> settleSpring(WidgetTester tester) async {
    await tester.pump();
    await tester.pumpAndSettle();
  }

  BorderRadius? resolvedRadius(WidgetTester tester, Finder material) {
    final Material m = tester.widget<Material>(material);
    final ShapeBorder? shape = m.shape;
    if (shape is RoundedRectangleBorder) {
      return shape.borderRadius.resolve(TextDirection.ltr);
    }
    if (shape is FushiMorphBorder) {
      final Size size = tester.getSize(material);
      final Path path = shape.getOuterPath(Offset.zero & size);
      // 取左上角：路径包围盒左上点到第一个非角点的距离不好量，直接比形状参数。
      // 此路径是 RoundedRectangleBorder → Path.addRRect：SDK 把 RRect 的
      // 四边编码进 Float32List，再由 getBounds 以 Float32List 读回。圆角不
      // 改外接矩形；零原点下右/下边就是宽/高。只转换预期边界的存储表示，
      // 精确比较整个 Rect（也检查原点），不额外允许亚像素误差。
      final Float32List edges = Float32List.fromList(<double>[
        0,
        0,
        size.width,
        size.height,
      ]);
      expect(
        path.getBounds(),
        Rect.fromLTRB(edges[0], edges[1], edges[2], edges[3]),
      );
      final double half = size.shortestSide / 2;
      final double r =
          (shape.radius + (half - shape.radius) * shape.startPill.clamp(0, 1))
              .clamp(0.0, half);
      return BorderRadius.circular(r);
    }
    return null;
  }

  group('FushiButtonMetrics', () {
    test('Compose token 尺寸表', () {
      expect(
        FushiButtonSize.values.map((FushiButtonSize s) {
          final FushiButtonMetrics m = FushiButtonMetrics.of(s);
          return <double>[
            m.height,
            m.squareRadius,
            m.pressedRadius,
            m.iconSize,
            m.outlineWidth,
          ];
        }).toList(),
        <List<double>>[
          <double>[32, 12, 8, 20, 1],
          <double>[40, 12, 8, 20, 1],
          <double>[56, 16, 12, 24, 1],
          <double>[96, 28, 16, 32, 2],
          <double>[136, 28, 16, 40, 3],
        ],
      );
    });

    test('toggle：圆形选中变方、方形选中变圆', () {
      expect(
        fushiButtonMorphSpec(
          FushiButtonSize.m,
          FushiButtonShape.round,
          selected: true,
        ).squared,
        isTrue,
      );
      expect(
        fushiButtonMorphSpec(
          FushiButtonSize.m,
          FushiButtonShape.square,
          selected: true,
        ).squared,
        isFalse,
      );
      expect(
        fushiButtonMorphSpec(
          FushiButtonSize.m,
          FushiButtonShape.square,
        ).squared,
        isTrue,
      );
    });
  });

  group('按钮尺寸档', () {
    testWidgets('MD3 各档高度，树里仍是 FilledButton', (WidgetTester tester) async {
      await pumpHost(
        tester,
        (_) => Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (final FushiButtonSize s in FushiButtonSize.values)
              FushiFilledButton(
                key: ValueKey<FushiButtonSize>(s),
                size: s,
                onPressed: () {},
                child: const Text('Go'),
              ),
          ],
        ),
      );
      expect(find.byType(FilledButton), findsNWidgets(5));
      final Map<FushiButtonSize, double> expected = <FushiButtonSize, double>{
        FushiButtonSize.xs: 32,
        FushiButtonSize.s: 40,
        FushiButtonSize.m: 56,
        FushiButtonSize.l: 96,
        FushiButtonSize.xl: 136,
      };
      for (final MapEntry<FushiButtonSize, double> e in expected.entries) {
        final Finder material = find.descendant(
          of: find.byKey(ValueKey<FushiButtonSize>(e.key)),
          matching: find.byType(Material),
        );
        expect(tester.getSize(material.first).height, e.value, reason: '$e');
      }
    });

    testWidgets('默认（无 size、圆形）与改造前一致：40 高胶囊', (WidgetTester tester) async {
      await pumpHost(
        tester,
        (_) => FushiOutlinedButton(onPressed: () {}, child: const Text('Go')),
      );
      final Finder material = find.descendant(
        of: find.byType(OutlinedButton),
        matching: find.byType(Material),
      );
      expect(tester.getSize(material.first).height, 40);
    });

    testWidgets('方形按钮常驻圆角；减少动画下仍是静态方圆角', (WidgetTester tester) async {
      for (final bool reduce in <bool>[false, true]) {
        await pumpHost(
          tester,
          (_) => FushiFilledButton(
            size: FushiButtonSize.m,
            shape: FushiButtonShape.square,
            onPressed: () {},
            child: const Text('Go'),
          ),
          reduceMotion: reduce,
        );
        await tester.pump(const Duration(milliseconds: 600));
        final Finder material = find
            .descendant(
              of: find.byType(FilledButton),
              matching: find.byType(Material),
            )
            .first;
        expect(
          resolvedRadius(tester, material),
          BorderRadius.circular(16),
          reason: 'reduceMotion=$reduce',
        );
      }
    });

    testWidgets('按下圆角收缩（弹簧），松手复原', (WidgetTester tester) async {
      await pumpHost(
        tester,
        (_) => FushiFilledButton(
          size: FushiButtonSize.l,
          onPressed: () {},
          child: const Text('Go'),
        ),
      );
      final Finder material = find
          .descendant(
            of: find.byType(FilledButton),
            matching: find.byType(Material),
          )
          .first;
      expect(resolvedRadius(tester, material), BorderRadius.circular(48));
      final TestGesture g = await tester.startGesture(
        tester.getCenter(find.byType(FilledButton)),
      );
      await settleSpring(tester);
      expect(resolvedRadius(tester, material), BorderRadius.circular(16));
      await g.up();
      await settleSpring(tester);
      expect(resolvedRadius(tester, material), BorderRadius.circular(48));
    });
  });

  group('按住时移出树（BUG-3058）', () {
    // 子树卸载时 InkWell 的手势识别器在 dispose 里补发 tap cancel，经共享的
    // statesController 回调到形变层；停用元素上再查 Theme 会断言。
    for (final (String name, Widget Function() build)
        in <(String, Widget Function())>[
          (
            'FushiFilledButton（FushiPressMorph）',
            () => FushiFilledButton(
              size: FushiButtonSize.l,
              onPressed: () {},
              child: const Text('Go'),
            ),
          ),
          (
            'FushiSplitButton',
            () => FushiSplitButton(
              label: const Text('Go'),
              onPressed: () {},
              menuChildren: <Widget>[
                MenuItemButton(onPressed: () {}, child: const Text('CSV')),
              ],
            ),
          ),
        ]) {
      testWidgets(name, (WidgetTester tester) async {
        bool show = true;
        late StateSetter outer;
        await pumpHost(tester, (StateSetter setState) {
          outer = setState;
          return show ? build() : const SizedBox();
        });
        final TestGesture g = await tester.startGesture(
          tester.getCenter(find.text('Go')),
        );
        await advance(tester, 100);
        outer(() => show = false);
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('Go'), findsNothing);
        await g.up();
        await tester.pump();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('FushiToggleButton', () {
    testWidgets('点击 / Enter 切换，选中变方 + primary 底，带 toggled 语义', (
      WidgetTester tester,
    ) async {
      bool on = false;
      final FocusNode node = FocusNode();
      addTearDown(node.dispose);
      await pumpHost(
        tester,
        (StateSetter setState) => FushiToggleButton(
          selected: on,
          focusNode: node,
          onChanged: (bool v) => setState(() => on = v),
          icon: const Icon(Icons.bookmark_border),
          selectedIcon: const Icon(Icons.bookmark),
          label: const Text('Save'),
        ),
      );
      expect(find.byType(FilledButton), findsOneWidget);
      await tester.tap(find.byType(FilledButton));
      await settleSpring(tester);
      expect(on, isTrue);
      expect(find.byIcon(Icons.bookmark), findsOneWidget);
      final Finder material = find
          .descendant(
            of: find.byType(FilledButton),
            matching: find.byType(Material),
          )
          .first;
      expect(resolvedRadius(tester, material), BorderRadius.circular(12));
      expect(
        tester.widget<Material>(material).color,
        Theme.of(tester.element(material)).colorScheme.primary,
      );
      final Semantics semantics = tester.widget<Semantics>(
        find
            .ancestor(
              of: find.byType(FilledButton),
              matching: find.byType(Semantics),
            )
            .first,
      );
      expect(semantics.properties.toggled, isTrue);
      await pressEnter(tester, node);
      expect(on, isFalse);
    });

    testWidgets(
      'Apple 设计系统：库 GlassToggle.button，点击 / Enter 切换，无 Expressive 形变',
      (WidgetTester tester) async {
        bool on = true;
        final FocusNode node = FocusNode();
        addTearDown(node.dispose);
        await pumpHost(
          tester,
          (StateSetter setState) => FushiToggleButton(
            selected: on,
            focusNode: node,
            onChanged: (bool v) => setState(() => on = v),
            icon: const Icon(Icons.bookmark_border),
            selectedIcon: const Icon(Icons.bookmark),
            label: const Text('Save'),
          ),
          glass: true,
        );
        expect(find.byType(FushiPressMorph), findsNothing);
        expect(find.byType(FilledButton), findsNothing);
        GlassToggle toggle() =>
            tester.widget<GlassToggle>(find.byType(GlassToggle));
        final BuildContext ctx = tester.element(find.text('Save'));
        // 选中 = 强调色 prominent 玻璃（画质 premium → 玻璃表面）；图标换成选中图标。
        expect(toggle().value, isTrue);
        expect(toggle().activeColor, appleColorsOf(ctx).accent);
        expect(toggle().surfaceStyle, GlassSurfaceStyle.glass);
        expect(find.byIcon(Icons.bookmark), findsOneWidget);
        await tester.tap(find.text('Save'));
        await tester.pump();
        expect(on, isFalse);
        expect(toggle().value, isFalse);
        expect(find.byIcon(Icons.bookmark_border), findsOneWidget);
        // 键盘 / 手柄：焦点落在库的 toggle 上，Enter 切换。
        await pressEnter(tester, node);
        expect(on, isTrue);
        // 库的键盘激活留一拍按下态（150ms 定时器）再松开，等它走完。
        await tester.pump(const Duration(milliseconds: 200));
      },
    );

    testWidgets('Apple 实色档（墨水屏 / 降低透明度）：GlassToggle 走 solid 表面', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.off,
            glassDesign: true,
          ),
          home: FushiGlassScope(
            child: Scaffold(
              body: Center(
                child: FushiToggleButton(
                  selected: false,
                  onChanged: (_) {},
                  label: const Text('Save'),
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        tester.widget<GlassToggle>(find.byType(GlassToggle)).surfaceStyle,
        GlassSurfaceStyle.solid,
      );
    });
  });

  group('FushiSplitButton', () {
    testWidgets('主按钮触发 onPressed；尾按钮开菜单、Esc 关闭、箭头翻转', (
      WidgetTester tester,
    ) async {
      int primary = 0;
      String? picked;
      await pumpHost(
        tester,
        (_) => FushiSplitButton(
          label: const Text('Export'),
          icon: const Icon(Icons.ios_share),
          onPressed: () => primary++,
          menuTooltip: 'More',
          menuChildren: <Widget>[
            MenuItemButton(
              onPressed: () => picked = 'csv',
              child: const Text('CSV'),
            ),
            MenuItemButton(
              onPressed: () => picked = 'json',
              child: const Text('JSON'),
            ),
          ],
        ),
      );
      expect(find.byType(FilledButton), findsNWidgets(2));
      await tester.tap(find.text('Export'));
      await tester.pump();
      expect(primary, 1);

      await tester.tap(find.byIcon(FushiIcons.expandMore));
      await advance(tester, 600);
      expect(find.text('CSV'), findsOneWidget);
      final Transform rotation = tester.widget<Transform>(
        find
            .ancestor(
              of: find.byIcon(FushiIcons.expandMore),
              matching: find.byType(Transform),
            )
            .first,
      );
      // 转了约 180°：变换矩阵的 x 轴分量取反。
      expect(rotation.transform.entry(0, 0), closeTo(-1, 0.05));

      // 点菜单外关闭（Esc 关闭由 MenuAnchor 自带）。
      await tester.tapAt(const Offset(4, 4));
      await advance(tester, 600);
      expect(find.text('CSV'), findsNothing);

      await tester.tap(find.byIcon(FushiIcons.expandMore));
      await advance(tester, 600);
      await tester.tap(find.text('JSON'));
      await advance(tester, 600);
      expect(picked, 'json');
    });

    testWidgets('外端全圆、内侧小圆角（S 档内角 4）', (WidgetTester tester) async {
      await pumpHost(
        tester,
        (_) => FushiSplitButton(
          label: const Text('Export'),
          onPressed: () {},
          menuChildren: <Widget>[
            MenuItemButton(onPressed: () {}, child: const Text('CSV')),
          ],
        ),
      );
      final Material lead = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(FilledButton).first,
              matching: find.byType(Material),
            )
            .first,
      );
      final FushiMorphBorder shape = lead.shape! as FushiMorphBorder;
      expect(shape.startPill, 1);
      expect(shape.endPill, 0);
      expect(shape.radius, 4);
    });

    testWidgets('Apple：单颗 pull-down 按钮，主操作是菜单首项', (WidgetTester tester) async {
      int primary = 0;
      String? picked;
      await pumpHost(
        tester,
        (_) => FushiSplitButton(
          label: const Text('Export'),
          onPressed: () => primary++,
          menuTooltip: 'More',
          menuChildren: <Widget>[
            MenuItemButton(
              onPressed: () => picked = 'csv',
              child: const Text('CSV'),
            ),
          ],
        ),
        glass: true,
      );
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(FushiPressMorph), findsNothing);
      expect(find.byType(FushiPlainButton), findsOneWidget);
      // 点按钮开菜单（不直接触发主操作）；首项是主操作。
      await tester.tap(find.text('Export'));
      await tester.pumpAndSettle();
      expect(primary, 0);
      expect(find.text('CSV'), findsOneWidget);
      expect(find.text('Export'), findsNWidgets(2));
      await tester.tap(find.text('Export').last);
      await tester.pumpAndSettle();
      expect(primary, 1);
      expect(find.text('CSV'), findsNothing);
      await tester.tap(find.text('Export'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('CSV'));
      await tester.pumpAndSettle();
      expect(picked, 'csv');
    });

    testWidgets('Apple：pull-down 按钮的读屏名称含主操作名与 menuTooltip', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      await pumpHost(
        tester,
        (_) => FushiSplitButton(
          label: const Text('Export'),
          onPressed: () {},
          menuTooltip: 'More',
          menuChildren: <Widget>[
            MenuItemButton(onPressed: () {}, child: const Text('CSV')),
          ],
        ),
        glass: true,
      );
      final SemanticsNode node = tester.getSemantics(
        find.byType(FushiPlainButton),
      );
      expect(
        node.label,
        contains('Export'),
        reason: '主操作挪进了菜单首项，读屏名称里必须仍有主操作名',
      );
      expect(node.label, contains('More'));
      expect(
        node.label.indexOf('Export'),
        lessThan(node.label.indexOf('More')),
        reason: '主操作名在前，menuTooltip 在后',
      );
      expect(node.getSemanticsData().flagsCollection.isButton, isTrue);
      semantics.dispose();
    });
  });

  group('FushiFab', () {
    testWidgets('三尺寸边长与圆角，树里仍是 FloatingActionButton', (
      WidgetTester tester,
    ) async {
      for (final (FushiFabSize size, double extent, double radius)
          in <(FushiFabSize, double, double)>[
            (FushiFabSize.regular, 56, 16),
            (FushiFabSize.medium, 80, 20),
            (FushiFabSize.large, 96, 28),
          ]) {
        await pumpHost(
          tester,
          (_) => const SizedBox(),
          fab: FushiFab(
            size: size,
            color: FushiFabColor.tertiaryContainer,
            icon: const Icon(Icons.add),
            onPressed: () {},
          ),
        );
        final Finder fab = find.byType(FloatingActionButton);
        expect(fab, findsOneWidget);
        expect(tester.getSize(fab), Size(extent, extent), reason: '$size');
        final RoundedRectangleBorder shape =
            tester.widget<FloatingActionButton>(fab).shape!
                as RoundedRectangleBorder;
        expect(shape.borderRadius, BorderRadius.circular(radius));
        expect(
          tester
              .widget<Material>(
                find.descendant(of: fab, matching: find.byType(Material)).first,
              )
              .color,
          Theme.of(tester.element(fab)).colorScheme.tertiaryContainer,
        );
      }
    });

    testWidgets('扩展 FAB 带文字', (WidgetTester tester) async {
      await pumpHost(
        tester,
        (_) => const SizedBox(),
        fab: FushiFab(
          icon: const Icon(Icons.add),
          label: const Text('New'),
          onPressed: () {},
        ),
      );
      expect(find.text('New'), findsOneWidget);
      expect(tester.getSize(find.byType(FloatingActionButton)).height, 56);
    });

    testWidgets('扩展 FAB 长文字在父级宽度上限内省略，不画出按钮外', (WidgetTester tester) async {
      // 详情页「继续观看 · <长集名>」：调用方给 maxWidth 280，文字必须在
      // 按钮内省略（反馈 ERvD_oEfQp：文字越过药丸右缘、没有省略号）。
      const String long = '继续观看 · ここまで二回も全裸になっているのにまだ終わらない長い長いエピソードタイトル';
      await pumpHost(
        tester,
        (_) => const SizedBox(),
        fab: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 280),
          child: FushiFab(
            icon: const Icon(Icons.play_arrow),
            label: const Text(
              long,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onPressed: () {},
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final Rect fab = tester.getRect(find.byType(FloatingActionButton));
      final Rect text = tester.getRect(find.text(long));
      final Rect icon = tester.getRect(find.byIcon(Icons.play_arrow));
      expect(fab.width, lessThanOrEqualTo(280));
      expect(text.left, greaterThanOrEqualTo(fab.left));
      expect(text.right, lessThanOrEqualTo(fab.right));
      expect(icon.left, greaterThanOrEqualTo(fab.left));
      expect(
        tester.renderObject<RenderParagraph>(find.text(long)).didExceedMaxLines,
        isTrue,
      );
    });

    testWidgets('扩展 FAB 短文字仍按内容收窄', (WidgetTester tester) async {
      await pumpHost(
        tester,
        (_) => const SizedBox(),
        fab: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 280),
          child: FushiFab(
            icon: const Icon(Icons.add),
            label: const Text('New'),
            onPressed: () {},
          ),
        ),
      );
      final Rect fab = tester.getRect(find.byType(FloatingActionButton));
      expect(fab.width, lessThan(200));
      final Rect text = tester.getRect(find.text('New'));
      final Rect icon = tester.getRect(find.byIcon(Icons.add));
      expect(text.left, greaterThan(icon.right));
      expect(fab.height, 56);
    });

    testWidgets('Apple：强调色玻璃圆钮 50，无 FloatingActionButton / 尺寸档', (
      WidgetTester tester,
    ) async {
      int pressed = 0;
      await pumpHost(
        tester,
        (_) => const SizedBox(),
        glass: true,
        fab: FushiFab(
          icon: const Icon(Icons.add),
          size: FushiFabSize.large,
          tooltip: 'Add',
          onPressed: () => pressed++,
        ),
      );
      expect(find.byType(FloatingActionButton), findsNothing);
      final Finder glass = find.byType(GlassButton);
      expect(glass, findsOneWidget);
      expect(tester.getSize(glass), const Size(50, 50));
      final BuildContext ctx = tester.element(glass);
      expect(
        tester.widget<GlassButton>(glass).settings?.glassColor,
        fushiGlassFill(ctx, tint: appleColorsOf(ctx).accent),
      );
      await tester.tap(glass);
      await tester.pump();
      expect(pressed, 1);
    });
  });

  group('FushiFabMenu', () {
    testWidgets('点开展开菜单项、点项执行并收起；Esc 收起焦点回 FAB', (WidgetTester tester) async {
      int imported = 0;
      final GlobalKey<FushiFabMenuState> key = GlobalKey<FushiFabMenuState>();
      await pumpHost(
        tester,
        (_) => const SizedBox(),
        fab: FushiFabMenu(
          key: key,
          icon: const Icon(Icons.add),
          tooltip: 'Add',
          closeTooltip: 'Close',
          items: <FushiFabMenuItem>[
            FushiFabMenuItem(
              icon: const Icon(Icons.file_open),
              label: 'Import',
              onPressed: () => imported++,
            ),
            FushiFabMenuItem(
              icon: const Icon(Icons.link),
              label: 'From URL',
              onPressed: () {},
            ),
          ],
        ),
      );
      expect(find.text('Import'), findsNothing);
      await tester.tap(find.byType(FloatingActionButton));
      await advance(tester, 800);
      expect(key.currentState!.isOpen, isTrue);
      expect(find.text('Import'), findsOneWidget);
      expect(find.byIcon(FushiIcons.close), findsOneWidget);
      await tester.tap(find.text('Import'));
      await advance(tester, 800);
      expect(imported, 1);
      expect(key.currentState!.isOpen, isFalse);
      expect(find.text('Import'), findsNothing);

      // 键盘：焦点到 FAB，Enter 展开，焦点进最近的菜单项，Esc 收起回 FAB。
      final FocusNode fabFocus = tester
          .widget<FloatingActionButton>(find.byType(FloatingActionButton))
          .focusNode!;
      fabFocus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await advance(tester, 800);
      expect(key.currentState!.isOpen, isTrue);
      expect(fabFocus.hasFocus, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await advance(tester, 800);
      expect(key.currentState!.isOpen, isFalse);
      expect(fabFocus.hasFocus, isTrue);
    });

    testWidgets('Apple：强调色圆钮 + pull-down 菜单，点项执行并收起', (
      WidgetTester tester,
    ) async {
      int imported = 0;
      final List<bool> changes = <bool>[];
      final GlobalKey<FushiFabMenuState> key = GlobalKey<FushiFabMenuState>();
      await pumpHost(
        tester,
        (_) => const SizedBox(),
        glass: true,
        fab: FushiFabMenu(
          key: key,
          icon: const Icon(Icons.add),
          tooltip: 'Add',
          onOpenChanged: changes.add,
          items: <FushiFabMenuItem>[
            FushiFabMenuItem(
              icon: const Icon(Icons.file_open),
              label: 'Import',
              onPressed: () => imported++,
            ),
          ],
        ),
      );
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(find.text('Import'), findsNothing);
      await tester.tap(find.byType(GlassButton));
      await tester.pumpAndSettle();
      expect(key.currentState!.isOpen, isTrue);
      expect(find.text('Import'), findsOneWidget);
      await tester.tap(find.text('Import'));
      await tester.pumpAndSettle();
      expect(imported, 1);
      expect(key.currentState!.isOpen, isFalse);
      expect(changes, <bool>[true, false]);
      // 外部 GlobalKey 开合照旧。
      key.currentState!.open();
      await tester.pumpAndSettle();
      expect(find.text('Import'), findsOneWidget);
      key.currentState!.close();
      await tester.pumpAndSettle();
      expect(find.text('Import'), findsNothing);
    });

    testWidgets('减少动画：瞬间展开（无中间帧）', (WidgetTester tester) async {
      await pumpHost(
        tester,
        (_) => const SizedBox(),
        reduceMotion: true,
        fab: FushiFabMenu(
          icon: const Icon(Icons.add),
          items: <FushiFabMenuItem>[
            FushiFabMenuItem(
              icon: const Icon(Icons.file_open),
              label: 'Import',
              onPressed: () {},
            ),
          ],
        ),
      );
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pump();
      final Opacity opacity = tester.widget<Opacity>(
        find
            .ancestor(of: find.text('Import'), matching: find.byType(Opacity))
            .first,
      );
      expect(opacity.opacity, 1);
    });
  });

  group('FushiSwitch M3E', () {
    testWidgets('MD3 默认带开 / 关 thumb 图标；墨水屏交回主题', (WidgetTester tester) async {
      await pumpHost(
        tester,
        (_) => FushiSwitch(value: false, onChanged: (_) {}),
      );
      final Switch sw = tester.widget<Switch>(find.byType(Switch));
      expect(sw.thumbIcon!.resolve(<WidgetState>{})!.icon, FushiIcons.close);
      expect(
        sw.thumbIcon!.resolve(<WidgetState>{WidgetState.selected})!.icon,
        FushiIcons.check,
      );
      await pumpHost(
        tester,
        (_) => FushiSwitch(value: false, onChanged: (_) {}),
        eink: true,
      );
      // 换主题走 MaterialApp 的 AnimatedTheme 过渡，首帧仍是旧主题。
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(find.byType(Switch)).thumbIcon, isNull);
    });
  });

  group('FushiSlider M3E', () {
    testWidgets('尺寸档改轨道粗细与把手高度；树里仍是 Slider', (WidgetTester tester) async {
      await pumpHost(
        tester,
        (_) => SizedBox(
          width: 300,
          child: FushiSlider(
            value: 0.4,
            size: FushiSliderSize.l,
            onChanged: (_) {},
          ),
        ),
      );
      expect(find.byType(Slider), findsOneWidget);
      final SliderThemeData data = SliderTheme.of(
        tester.element(find.byType(Slider)),
      );
      expect(data.trackHeight, 56);
      expect(data.thumbSize!.resolve(<WidgetState>{}), const Size(4, 68));
    });

    testWidgets('竖直滑块：旋转 90°，方向键上增大', (WidgetTester tester) async {
      double v = 0.5;
      final FocusNode node = FocusNode();
      addTearDown(node.dispose);
      await pumpHost(
        tester,
        (StateSetter setState) => SizedBox(
          height: 240,
          child: FushiSlider(
            value: v,
            divisions: 10,
            axis: Axis.vertical,
            focusNode: node,
            onChanged: (double x) => setState(() => v = x),
          ),
        ),
      );
      expect(find.byType(RotatedBox), findsOneWidget);
      final Size size = tester.getSize(find.byType(RotatedBox));
      expect(size.height, greaterThan(size.width));
      node.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(v, closeTo(0.6, 1e-9));
    });
  });

  group('Icon button L / XL', () {
    testWidgets('XL 136 方形圆角 28', (WidgetTester tester) async {
      await pumpHost(
        tester,
        (_) => FushiIconButtonControl.filled(
          size: ButtonSizeVariant.xLarge,
          shape: ButtonShapeVariant.square,
          onPressed: () {},
          icon: const Icon(Icons.play_arrow),
        ),
      );
      final Finder material = find
          .descendant(
            of: find.byType(IconButton),
            matching: find.byType(Material),
          )
          .first;
      expect(tester.getSize(material), const Size(136, 136));
      expect(resolvedRadius(tester, material), BorderRadius.circular(28));
    });
  });

  group('chip 强调色', () {
    testWidgets('MD3 选中铺强调色、未选淡色块', (WidgetTester tester) async {
      const Color accent = Color(0xFFE91E63);
      await pumpHost(
        tester,
        (_) => const Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            FushiFilterChip(
              key: ValueKey<String>('on'),
              label: Text('Tag'),
              selected: true,
              accentColor: accent,
              onSelected: null,
            ),
            FushiChoiceChip(
              key: ValueKey<String>('off'),
              label: Text('Tag'),
              selected: false,
              accentColor: accent,
            ),
          ],
        ),
      );
      final ChipThemeData on = ChipTheme.of(
        tester.element(find.byType(FilterChip)),
      );
      expect(on.selectedColor, accent);
      final ChipThemeData off = ChipTheme.of(
        tester.element(find.byType(ChoiceChip)),
      );
      expect(off.backgroundColor, isNot(accent));
      expect(
        off.backgroundColor,
        fushiAccentChipColors(
          accent,
          Theme.of(tester.element(find.byType(ChoiceChip))).colorScheme,
        ).unselected,
      );
    });
  });
}
