import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:material_ui/material_ui.dart';

/// 按住会弹菜单的按钮：菜单立即展开、不弹名称提示；手指不抬滑到某项松开即选，
/// 原地松开则菜单留着。三种外观都能按住打开，滑选由流体菜单（Fushi / Apple）接手。
///
/// 菜单是路由时 [Navigator] 会在 push 里取消按着的指针，所以测试 binding 必须和真
/// App 一样混入 [FushiHeldFingerBinding]，否则测的不是用户走的那条路径。
class _Binding extends AutomatedTestWidgetsFlutterBinding
    with FushiHeldFingerBinding {}

enum _Skin { fushi, apple, eink }

ThemeData _theme(_Skin skin, TargetPlatform platform) {
  final ColorScheme scheme = ColorScheme.fromSeed(seedColor: Colors.teal);
  final TextTheme text = Typography.material2021().black;
  return switch (skin) {
    _Skin.fushi => buildFushiThemeData(scheme: scheme, textTheme: text),
    _Skin.apple => buildFushiThemeData(
      scheme: scheme,
      textTheme: text,
      glass: FushiGlassMaterial.premium,
      glassDesign: true,
    ),
    _Skin.eink => buildFushiThemeData(
      scheme: scheme,
      textTheme: text,
      eink: true,
    ),
  }.copyWith(platform: platform);
}

void main() {
  _Binding();

  late List<MethodCall> haptics;

  setUp(() {
    FushiHeldFinger.instance.reset();
    haptics = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
          MethodCall call,
        ) async {
          // 只认打开菜单那一下；禁用的按钮长按仍弹名称提示，那一下震动是 Tooltip 的。
          if (call.method == 'HapticFeedback.vibrate' &&
              call.arguments == 'HapticFeedbackType.mediumImpact') {
            haptics.add(call);
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<List<int>> pumpMenu(
    WidgetTester tester, {
    _Skin skin = _Skin.apple,
    TargetPlatform platform = TargetPlatform.iOS,
    int items = 3,
    bool enabled = true,
  }) async {
    final List<int> picked = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: _theme(skin, platform),
        builder: (BuildContext context, Widget? child) =>
            FushiGlassScope(child: child!),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.only(top: 40),
              child: FushiPopupMenuButton<int>(
                tooltip: 'more-tip',
                enabled: enabled,
                onSelected: picked.add,
                itemBuilder: (_) => <PopupMenuEntry<int>>[
                  for (int i = 0; i < items; i++)
                    PopupMenuItem<int>(value: i, child: Text('item $i')),
                ],
                child: const SizedBox(
                  width: 120,
                  height: 44,
                  child: Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return picked;
  }

  /// 按住到菜单打开，手指仍按着。
  Future<TestGesture> hold(
    WidgetTester tester, {
    PointerDeviceKind kind = PointerDeviceKind.touch,
  }) async {
    final TestGesture finger = await tester.startGesture(
      tester.getCenter(find.text('open')),
      kind: kind,
    );
    await tester.pump(
      kFushiMenuPressHoldDelay + const Duration(milliseconds: 20),
    );
    await settle(tester);
    return finger;
  }

  /// 分几步滑到 [to]：真手指不会一帧跳到位。
  Future<void> slide(WidgetTester tester, TestGesture finger, Offset to) async {
    final Offset from = tester.getCenter(find.text('open'));
    for (int i = 1; i <= 6; i++) {
      await finger.moveTo(Offset.lerp(from, to, i / 6)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  for (final _Skin skin in <_Skin>[_Skin.fushi, _Skin.apple]) {
    testWidgets('${skin.name}: 按住展开菜单，滑到某项松开即选', (WidgetTester tester) async {
      final List<int> picked = await pumpMenu(tester, skin: skin);
      final TestGesture finger = await hold(tester);
      expect(find.text('item 1'), findsOneWidget);
      expect(find.text('more-tip'), findsNothing, reason: '按住不该再弹名称提示');
      expect(haptics, hasLength(1));

      await slide(tester, finger, tester.getCenter(find.text('item 1')));
      expect(picked, isEmpty, reason: '手指没抬起之前不算选中');
      await finger.up();
      await settle(tester);
      expect(picked, <int>[1]);
      expect(find.text('item 1'), findsNothing, reason: '选中后菜单收起');
    });

    testWidgets('${skin.name}: 原地松开菜单留着，仍可点选', (WidgetTester tester) async {
      final List<int> picked = await pumpMenu(tester, skin: skin);
      final TestGesture finger = await hold(tester);
      await finger.up();
      await settle(tester);
      expect(picked, isEmpty);
      expect(find.text('item 2'), findsOneWidget);
      await tester.tap(find.text('item 2'));
      await settle(tester);
      expect(picked, <int>[2]);
    });

    testWidgets('${skin.name}: 滑出菜单外松开不选中任何一项', (WidgetTester tester) async {
      final List<int> picked = await pumpMenu(tester, skin: skin);
      final TestGesture finger = await hold(tester);
      await slide(tester, finger, const Offset(20, 560));
      await finger.up();
      await settle(tester);
      expect(picked, isEmpty);
    });
  }

  testWidgets('长菜单：停在下缘会自动滚动，能滑选到屏外的项', (WidgetTester tester) async {
    final List<int> picked = await pumpMenu(tester, items: 40);
    final TestGesture finger = await hold(tester);
    final ScrollableState list = tester.state<ScrollableState>(
      find
          .ancestor(of: find.text('item 1'), matching: find.byType(Scrollable))
          .first,
    );
    expect(list.position.pixels, 0);
    final Rect viewport = tester.getRect(find.byWidget(list.widget));
    final Offset edge = Offset(viewport.center.dx, viewport.bottom - 8);
    await slide(tester, finger, edge);
    for (int i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(list.position.pixels, greaterThan(200));
    await finger.up();
    await settle(tester);
    expect(picked, hasLength(1));
    expect(picked.single, greaterThan(10), reason: '选中的是滚出来的那一项');
  });

  testWidgets('墨水屏：按住展开菜单，不弹名称提示', (WidgetTester tester) async {
    final List<int> picked = await pumpMenu(
      tester,
      skin: _Skin.eink,
      platform: TargetPlatform.android,
    );
    final TestGesture finger = await hold(tester);
    expect(find.text('item 1'), findsOneWidget);
    expect(find.text('more-tip'), findsNothing);
    await finger.up();
    await settle(tester);
    expect(find.text('item 1'), findsOneWidget);
    await tester.tap(find.text('item 1'));
    await settle(tester);
    expect(picked, <int>[1]);
  });

  testWidgets('禁用的按钮按住不展开', (WidgetTester tester) async {
    await pumpMenu(tester, enabled: false);
    final TestGesture finger = await hold(tester);
    expect(find.text('item 1'), findsNothing);
    expect(haptics, isEmpty);
    await finger.up();
    await settle(tester);
  });

  testWidgets('鼠标按住不展开，点击照常', (WidgetTester tester) async {
    final List<int> picked = await pumpMenu(
      tester,
      platform: TargetPlatform.macOS,
    );
    final TestGesture mouse = await hold(tester, kind: PointerDeviceKind.mouse);
    expect(find.text('item 1'), findsNothing);
    await mouse.up();
    await settle(tester);
    expect(find.text('item 1'), findsOneWidget);
    expect(picked, isEmpty);
  });
}
