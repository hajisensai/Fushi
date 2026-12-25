import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoIcons;
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/pages/implementations/music/apple/apple_music_list_layout.dart';
import 'package:fushi/src/utils/adaptive/adaptive_navigation.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_menu.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:material_ui/material_ui.dart';

/// 按住按钮打开的不只是菜单：手机上的筛选是底部弹层，倍速是锚定面板，底栏「更多」压在
/// 库自己的标签栏手势上。手指都不抬，滑到哪个控件松开就等于点哪个；打开之后这根手指
/// 不再归原来的控件（底栏不会一边滑选一边切标签）。
///
/// 菜单自身的滑选在 fushi_menu_press_hold_test.dart。
class _Binding extends AutomatedTestWidgetsFlutterBinding
    with FushiHeldFingerBinding {}

enum _Skin { fushi, apple, eink }

ThemeData _theme(_Skin skin, TargetPlatform platform) => buildFushiThemeData(
  scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
  textTheme: Typography.material2021().black,
  glass: skin == _Skin.apple
      ? FushiGlassMaterial.premium
      : FushiGlassMaterial.off,
  glassDesign: skin == _Skin.apple,
  eink: skin == _Skin.eink,
).copyWith(platform: platform);

void main() {
  _Binding();

  setUp(() {
    FushiHeldFinger.instance.reset();
    LocaleSettings.setLocale(AppLocale.en);
  });

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpHost(
    WidgetTester tester, {
    required _Skin skin,
    Widget? body,
    Widget? bottomBar,
    TargetPlatform platform = TargetPlatform.iOS,
    TextDirection direction = TextDirection.ltr,
    Size size = const Size(390, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: _theme(skin, platform),
        themeAnimationDuration: Duration.zero,
        builder: (BuildContext context, Widget? child) => Directionality(
          textDirection: direction,
          child: FushiGlassScope(child: FushiFocusRoot(child: child!)),
        ),
        home: Scaffold(
          body: body ?? const SizedBox.expand(),
          bottomNavigationBar: bottomBar,
        ),
      ),
    );
    await settle(tester);
  }

  Future<TestGesture> hold(WidgetTester tester, Offset at) async {
    final TestGesture finger = await tester.startGesture(
      at,
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(
      kFushiMenuPressHoldDelay + const Duration(milliseconds: 20),
    );
    await settle(tester);
    return finger;
  }

  Future<void> slide(
    WidgetTester tester,
    TestGesture finger,
    Offset from,
    Offset to,
  ) async {
    for (int i = 1; i <= 8; i++) {
      await finger.moveTo(Offset.lerp(from, to, i / 8)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  const ValueKey<String> openKey = ValueKey<String>('open');

  /// 一枚按住即开的按钮，打开的面板里有两枚 chip。
  Widget opener(void Function(BuildContext context) open) => Align(
    alignment: Alignment.topCenter,
    child: Padding(
      padding: const EdgeInsets.only(top: 40),
      child: Builder(
        builder: (BuildContext context) => FushiIconButton(
          key: openKey,
          icon: FushiIcons.filter,
          tooltip: 'filter-tip',
          opensMenu: true,
          onTap: () => open(context),
        ),
      ),
    ),
  );

  for (final _Skin skin in _Skin.values) {
    testWidgets('${skin.name}: 底部弹层里滑到控件松开等于点它，弹层留着', (
      WidgetTester tester,
    ) async {
      final Set<String> on = <String>{};
      await pumpHost(
        tester,
        skin: skin,
        body: opener(
          (BuildContext context) => adaptiveModalSheet<void>(
            context: context,
            builder: (_) => StatefulBuilder(
              builder: (BuildContext context, StateSetter setState) => SizedBox(
                height: 260,
                child: Column(
                  children: <Widget>[
                    const SizedBox(height: 60, child: Text('sheet title')),
                    for (final String name in <String>['A', 'B'])
                      Padding(
                        padding: const EdgeInsets.all(8),
                        child: FushiFilterChip(
                          label: Text('chip $name'),
                          selected: on.contains(name),
                          onSelected: (bool value) => setState(
                            () => value ? on.add(name) : on.remove(name),
                          ),
                        ),
                      ),
                    const FushiFilterChip(
                      label: Text('disabled'),
                      onSelected: null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final Offset from = tester.getCenter(find.byKey(openKey));
      final TestGesture finger = await hold(tester, from);
      expect(find.text('chip B'), findsOneWidget, reason: '手指没抬就展开');
      expect(find.text('filter-tip'), findsNothing);

      await slide(tester, finger, from, tester.getCenter(find.text('chip B')));
      expect(on, isEmpty, reason: '手指没抬起之前不算点');
      await finger.up();
      await settle(tester);
      expect(on, <String>{'B'});
      expect(find.text('chip A'), findsOneWidget, reason: '面板留着继续选');

      // 之后就是普通的点按。
      await tester.tap(find.text('chip A'));
      await settle(tester);
      expect(on, <String>{'A', 'B'});
    });

    testWidgets('${skin.name}: 弹层里抬在空白或禁用的控件上什么也不做', (
      WidgetTester tester,
    ) async {
      int taps = 0;
      await pumpHost(
        tester,
        skin: skin,
        body: opener(
          (BuildContext context) => adaptiveModalSheet<void>(
            context: context,
            builder: (_) => SizedBox(
              height: 220,
              child: Column(
                children: <Widget>[
                  const SizedBox(height: 60, child: Text('sheet title')),
                  FushiFilterChip(
                    label: const Text('chip'),
                    onSelected: (_) => taps++,
                  ),
                  const FushiFilterChip(
                    label: Text('disabled'),
                    onSelected: null,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final Offset from = tester.getCenter(find.byKey(openKey));
      for (final String end in <String>['sheet title', 'disabled']) {
        final TestGesture finger = await hold(tester, from);
        await slide(tester, finger, from, tester.getCenter(find.text('chip')));
        await slide(
          tester,
          finger,
          tester.getCenter(find.text('chip')),
          tester.getCenter(find.text(end)),
        );
        await finger.up();
        await settle(tester);
        expect(taps, 0, reason: end);
        expect(find.text('sheet title'), findsOneWidget);
        Navigator.of(tester.element(find.text('sheet title'))).pop();
        await settle(tester);
        expect(find.text('sheet title'), findsNothing);
      }
    });

    testWidgets('${skin.name}: 锚定面板里滑到控件松开等于点它', (WidgetTester tester) async {
      final List<String> tapped = <String>[];
      Widget panel(BuildContext context) => Material(
        type: MaterialType.transparency,
        child: SizedBox(
          width: 280,
          height: 160,
          child: Column(
            children: <Widget>[
              for (final String name in <String>['A', 'B'])
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: FushiFilterChip(
                    label: Text('chip $name'),
                    onSelected: (_) => tapped.add(name),
                  ),
                ),
            ],
          ),
        ),
      );
      await pumpHost(
        tester,
        skin: skin,
        body: opener((BuildContext context) {
          final RenderBox box = context.findRenderObject()! as RenderBox;
          final Rect anchor = box.localToGlobal(Offset.zero) & box.size;
          Navigator.of(context).push(
            FushiAnchoredPopoverRoute<void>(
              context: context,
              builder: (_) => FushiAnchoredPopover(
                anchor: anchor,
                width: 280,
                contentBuilder: panel,
                flatBuilder: (BuildContext context) =>
                    Align(alignment: Alignment.center, child: panel(context)),
              ),
            ),
          );
        }),
      );
      final Offset from = tester.getCenter(find.byKey(openKey));
      final TestGesture finger = await hold(tester, from);
      expect(find.text('chip B'), findsOneWidget);
      await slide(tester, finger, from, tester.getCenter(find.text('chip B')));
      expect(tapped, isEmpty);
      await finger.up();
      await settle(tester);
      expect(tapped, <String>['B']);
      expect(find.text('chip B'), findsOneWidget);
    });
  }

  testWidgets('打开之后手指不再归原来的控件：外层横拖收不到滑选', (WidgetTester tester) async {
    double dragged = 0;
    bool ended = false;
    await pumpHost(
      tester,
      skin: _Skin.apple,
      body: GestureDetector(
        onHorizontalDragUpdate: (DragUpdateDetails d) =>
            dragged += d.primaryDelta!,
        onHorizontalDragEnd: (_) => ended = true,
        child: opener(
          (BuildContext context) => adaptiveModalSheet<void>(
            context: context,
            builder: (_) => const SizedBox(height: 200, child: Text('sheet')),
          ),
        ),
      ),
    );
    final Offset from = tester.getCenter(find.byKey(openKey));
    final TestGesture finger = await hold(tester, from);
    await slide(tester, finger, from, from + const Offset(150, 0));
    await finger.up();
    await settle(tester);
    expect(dragged, 0);
    expect(ended, isFalse);
  });

  group('Apple 底栏「更多」', () {
    const List<String> names = <String>[
      'Home',
      'Books',
      'Video',
      'Music',
      'Games',
      'Manga',
      'Settings',
    ];
    final List<AdaptiveNavItem> items = <AdaptiveNavItem>[
      for (final String name in names)
        AdaptiveNavItem(icon: Icons.circle_outlined, label: name),
    ];

    Future<List<int>> pumpBar(
      WidgetTester tester, {
      required TargetPlatform platform,
      TextDirection direction = TextDirection.ltr,
      bool minimized = false,
    }) async {
      final List<int> selected = <int>[];
      await pumpHost(
        tester,
        skin: _Skin.apple,
        platform: platform,
        direction: direction,
        bottomBar: Builder(
          builder: (BuildContext context) => adaptiveBottomBar(
            context: context,
            currentIndex: 0,
            onTap: selected.add,
            items: items,
            showLabels: false,
            glassMinimized: minimized,
            onGlassExpand: () {},
          ),
        ),
      );
      return selected;
    }

    /// 「更多」一格的中心（库会同时挂出未选中行与选中行，取第一份）。
    Offset more(WidgetTester tester) =>
        tester.getCenter(find.byIcon(CupertinoIcons.ellipsis).first);

    // iOS 的底栏按「可能压在正文网页上」处理，库抬手才选中；别的平台按下即选。
    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.iOS,
      TargetPlatform.android,
    ]) {
      for (final TextDirection direction in TextDirection.values) {
        testWidgets('${platform.name} ${direction.name}: 按住展开，滑到某项松开只切到那一项', (
          WidgetTester tester,
        ) async {
          final List<int> selected = await pumpBar(
            tester,
            platform: platform,
            direction: direction,
          );
          final Offset from = more(tester);
          expect(from.dx < 195, direction == TextDirection.rtl);
          final TestGesture finger = await hold(tester, from);
          expect(find.text('Manga'), findsOneWidget, reason: '手指没抬就展开');
          expect(selected, isEmpty);

          await slide(
            tester,
            finger,
            from,
            tester.getCenter(find.text('Manga')),
          );
          expect(selected, isEmpty, reason: '滑选途中底栏不能跟着切标签');
          await finger.up();
          await settle(tester);
          expect(selected, <int>[names.indexOf('Manga')]);
          expect(find.text('Manga'), findsNothing);
        });
      }
    }

    testWidgets('原地松开菜单留着，点按照常打开', (WidgetTester tester) async {
      final List<int> selected = await pumpBar(
        tester,
        platform: TargetPlatform.iOS,
      );
      final TestGesture finger = await hold(tester, more(tester));
      await finger.up();
      await settle(tester);
      expect(find.text('Settings'), findsOneWidget);
      await tester.tap(find.text('Settings'));
      await settle(tester);
      expect(selected, <int>[names.indexOf('Settings')]);

      await tester.tapAt(more(tester));
      await settle(tester);
      expect(find.text('Manga'), findsOneWidget);
    });
  });

  testWidgets('Apple 列表行：按住文字弹菜单，按住行尾开关不弹', (WidgetTester tester) async {
    int opened = 0;
    bool value = false;
    await pumpHost(
      tester,
      skin: _Skin.apple,
      body: StatefulBuilder(
        builder: (BuildContext context, StateSetter setState) =>
            AppleMusicListRow(
              icon: FushiIcons.browserExtension,
              title: 'Plugin',
              opensMenu: true,
              onTap: () => opened++,
              trailing: FushiSwitch(
                value: value,
                onChanged: (bool v) => setState(() => value = v),
              ),
            ),
      ),
    );
    TestGesture finger = await hold(
      tester,
      tester.getCenter(find.text('Plugin')),
    );
    expect(opened, 1);
    await finger.up();
    await settle(tester);
    expect(opened, 1, reason: '抬手不能再触发一次点按');

    finger = await hold(tester, tester.getCenter(find.byType(FushiSwitch)));
    await finger.up();
    await settle(tester);
    expect(opened, 1);
  });
}
