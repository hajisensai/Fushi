// 「任意处拖动返回」：装在主题转场外壳里，每一页自动获得。
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/adaptive/fushi_drag_back_gesture.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_transitions_themes.dart';
import 'package:material_ui/material_ui.dart';

const Map<String, PageTransitionsTheme> _themes =
    <String, PageTransitionsTheme>{
      'material': fushiMaterialPageTransitionsTheme,
      'apple': fushiApplePageTransitionsTheme,
    };

const Offset _middle = Offset(300, 300);

final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();

Widget _app(
  PageTransitionsTheme transitions, {
  TargetPlatform platform = TargetPlatform.android,
  bool reduceMotion = false,
  TextDirection direction = TextDirection.ltr,
}) => MaterialApp(
  navigatorKey: _navKey,
  theme: ThemeData(platform: platform, pageTransitionsTheme: transitions),
  builder: (BuildContext context, Widget? child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
    child: Directionality(textDirection: direction, child: child!),
  ),
  home: const Scaffold(body: Text('home')),
);

Future<Route<void>> _push(WidgetTester tester, Widget page) async {
  final Route<void> route = MaterialPageRoute<void>(
    builder: (_) => Scaffold(body: page),
  );
  _navKey.currentState!.push<void>(route);
  await tester.pumpAndSettle();
  return route;
}

class _OwnsDrag extends StatelessWidget implements FushiOwnsHorizontalDrag {
  const _OwnsDrag();

  @override
  Widget build(BuildContext context) => const Center(child: Text('page'));
}

void _expectBalanced() =>
    expect(_navKey.currentState!.userGestureInProgress, isFalse);

/// 从 [from] 分多步慢慢拖 [by]，不松手。一步到位的 `dragFrom` 会把认领那一步的整段
/// 位移吞掉（`DragStartBehavior.start`），「没触发」类断言会因此假绿。
Future<TestGesture> _dragHeld(
  WidgetTester tester,
  Offset by, {
  Offset from = _middle,
  PointerDeviceKind kind = PointerDeviceKind.touch,
}) async {
  final TestGesture gesture = await tester.startGesture(from, kind: kind);
  for (int i = 0; i < 20; i++) {
    await gesture.moveBy(by / 20);
    await tester.pump(const Duration(milliseconds: 20));
  }
  // 停一下，速度归零：只按距离判。
  await tester.pump(const Duration(milliseconds: 300));
  return gesture;
}

Future<void> _drag(
  WidgetTester tester,
  Offset by, {
  Offset from = _middle,
  PointerDeviceKind kind = PointerDeviceKind.touch,
}) async {
  final TestGesture gesture = await _dragHeld(
    tester,
    by,
    from: from,
    kind: kind,
  );
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  for (final MapEntry<String, PageTransitionsTheme> theme in _themes.entries) {
    for (final TargetPlatform platform in <TargetPlatform>[
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    ]) {
      testWidgets('${theme.key} ${platform.name}：页面中间拖过阈值就返回，全程跟手', (
        WidgetTester tester,
      ) async {
        await tester.pumpWidget(_app(theme.value, platform: platform));
        await _push(tester, const Center(child: Text('page')));

        final TestGesture gesture = await _dragHeld(
          tester,
          const Offset(300, 0),
        );
        expect(find.text('home'), findsOneWidget);
        final double before = tester.getCenter(find.text('page')).dx;
        await gesture.moveBy(const Offset(150, 0));
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          tester.getCenter(find.text('page')).dx - before,
          closeTo(150, 0.5),
        );
        expect(_navKey.currentState!.userGestureInProgress, isTrue);

        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.text('page'), findsNothing);
        expect(tester.getTopLeft(find.text('home')).dx, 0);
        _expectBalanced();
      });
    }

    testWidgets('${theme.key}：没过阈值弹回原位', (WidgetTester tester) async {
      await tester.pumpWidget(_app(theme.value));
      final Route<void> route = await _push(
        tester,
        const Center(child: Text('page')),
      );
      final Offset rest = tester.getCenter(find.text('page'));

      final TestGesture gesture = await _dragHeld(tester, const Offset(150, 0));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(route.isCurrent, isTrue);
      expect(tester.getCenter(find.text('page')), rest);
      _expectBalanced();

      // 弹回后还能再拖一次。
      final TestGesture again = await _dragHeld(tester, const Offset(450, 0));
      await again.up();
      await tester.pumpAndSettle();
      expect(find.text('page'), findsNothing);
      _expectBalanced();
    });
  }

  testWidgets('距离不够但甩得快也返回', (WidgetTester tester) async {
    await tester.pumpWidget(_app(fushiMaterialPageTransitionsTheme));
    await _push(tester, const Center(child: Text('page')));
    await tester.flingFrom(_middle, const Offset(150, 0), 1500);
    await tester.pumpAndSettle();
    expect(find.text('page'), findsNothing);
    _expectBalanced();
  });

  testWidgets('从右到左的语言向左拖返回，向右不动', (WidgetTester tester) async {
    await tester.pumpWidget(
      _app(fushiMaterialPageTransitionsTheme, direction: TextDirection.rtl),
    );
    await _push(tester, const Center(child: Text('page')));
    await _drag(tester, const Offset(450, 0));
    await tester.pumpAndSettle();
    expect(find.text('page'), findsOneWidget);
    await _drag(tester, const Offset(-450, 0), from: const Offset(600, 300));
    await tester.pumpAndSettle();
    expect(find.text('page'), findsNothing);
  });

  testWidgets('鼠标横拖不返回', (WidgetTester tester) async {
    await tester.pumpWidget(_app(fushiMaterialPageTransitionsTheme));
    await _push(tester, const Center(child: Text('page')));
    await _drag(tester, const Offset(500, 0), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(find.text('page'), findsOneWidget);
    _expectBalanced();
  });

  testWidgets('第二根手指落下就不是返回', (WidgetTester tester) async {
    await tester.pumpWidget(_app(fushiMaterialPageTransitionsTheme));
    await _push(tester, const Center(child: Text('page')));
    final TestGesture first = await tester.startGesture(_middle);
    final TestGesture second = await tester.startGesture(
      const Offset(400, 400),
    );
    await first.moveBy(const Offset(400, 0));
    await tester.pump();
    await first.up();
    await second.up();
    await tester.pumpAndSettle();
    expect(find.text('page'), findsOneWidget);
    _expectBalanced();
  });

  group('页面里的内容优先', () {
    final Map<String, Widget> contents = <String, Widget>{
      '横向列表': ListView(
        scrollDirection: Axis.horizontal,
        children: <Widget>[
          for (int i = 0; i < 20; i++) SizedBox(width: 200, child: Text('$i')),
        ],
      ),
      '滑条': StatefulBuilder(
        builder: (BuildContext context, StateSetter _) =>
            Center(child: Slider(value: 0.4, onChanged: (_) {})),
      ),
      '文本框': const TextField(maxLines: null, expands: true),
      '单指平移 / 缩放': InteractiveViewer(child: const SizedBox.expand()),
      '视频纹理': const Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Texture(textureId: 1),
          // 播放器的控制层盖在纹理上面。
          ColoredBox(color: Colors.transparent, child: SizedBox.expand()),
        ],
      ),
      '声明自己处理横滑的区域': const _OwnsDrag(),
    };
    for (final MapEntry<String, Widget> entry in contents.entries) {
      testWidgets(entry.key, (WidgetTester tester) async {
        await tester.pumpWidget(_app(fushiMaterialPageTransitionsTheme));
        final Route<void> route = await _push(tester, entry.value);
        final TestGesture gesture = await _dragHeld(
          tester,
          const Offset(450, 0),
        );
        expect(_navKey.currentState!.userGestureInProgress, isFalse);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(route.isCurrent, isTrue);
        _expectBalanced();
      });
    }

    testWidgets('没显示的分区里有也不影响', (WidgetTester tester) async {
      await tester.pumpWidget(_app(fushiMaterialPageTransitionsTheme));
      final Route<void> route = await _push(
        tester,
        const IndexedStack(
          children: <Widget>[
            Center(child: Text('page')),
            _OwnsDrag(),
          ],
        ),
      );
      final TestGesture gesture = await _dragHeld(tester, const Offset(450, 0));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(route.isActive, isFalse);
    });

    testWidgets('纵向列表照常滚动', (WidgetTester tester) async {
      await tester.pumpWidget(_app(fushiMaterialPageTransitionsTheme));
      final ScrollController scroll = ScrollController();
      addTearDown(scroll.dispose);
      final Route<void> route = await _push(
        tester,
        ListView(
          controller: scroll,
          children: <Widget>[
            for (int i = 0; i < 50; i++)
              SizedBox(height: 100, child: Text('$i')),
          ],
        ),
      );
      await _drag(tester, const Offset(20, -200));
      await tester.pumpAndSettle();
      expect(scroll.offset, greaterThan(100));
      expect(route.isCurrent, isTrue);
    });
  });

  testWidgets('首页不响应', (WidgetTester tester) async {
    await tester.pumpWidget(_app(fushiMaterialPageTransitionsTheme));
    await _drag(tester, const Offset(450, 0));
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
    _expectBalanced();
  });

  testWidgets('PopScope 拦返回：走 maybePop，页面留着、弹回原位', (WidgetTester tester) async {
    await tester.pumpWidget(_app(fushiMaterialPageTransitionsTheme));
    final List<bool> log = <bool>[];
    await _push(
      tester,
      PopScope<Object?>(
        canPop: false,
        onPopInvokedWithResult: (bool didPop, Object? _) => log.add(didPop),
        child: const Center(child: Text('page')),
      ),
    );
    final Offset rest = tester.getCenter(find.text('page'));
    await _drag(tester, const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(log, <bool>[false]);
    expect(tester.getCenter(find.text('page')), rest);
    _expectBalanced();
  });

  testWidgets('拖着的时候页面改成拦返回：弹回并问页面', (WidgetTester tester) async {
    await tester.pumpWidget(_app(fushiMaterialPageTransitionsTheme));
    final List<bool> log = <bool>[];
    final ValueNotifier<bool> canPop = ValueNotifier<bool>(true);
    addTearDown(canPop.dispose);
    final Route<void> route = await _push(
      tester,
      ValueListenableBuilder<bool>(
        valueListenable: canPop,
        builder: (BuildContext context, bool value, _) => PopScope<Object?>(
          canPop: value,
          onPopInvokedWithResult: (bool didPop, Object? _) => log.add(didPop),
          child: const Center(child: Text('page')),
        ),
      ),
    );
    final TestGesture gesture = await _dragHeld(tester, const Offset(450, 0));
    canPop.value = false;
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(log, <bool>[false]);
    expect(route.isCurrent, isTrue);
    _expectBalanced();
  });

  group('手势中途路由变化后计数配平', () {
    Future<void> check(
      WidgetTester tester,
      void Function(NavigatorState navigator, Route<void> route) change,
    ) async {
      await tester.pumpWidget(_app(fushiMaterialPageTransitionsTheme));
      final Route<void> route = await _push(
        tester,
        const Center(child: Text('page')),
      );
      final TestGesture gesture = await _dragHeld(tester, const Offset(200, 0));
      expect(_navKey.currentState!.userGestureInProgress, isTrue);
      change(_navKey.currentState!, route);
      await tester.pump();
      await gesture.moveBy(const Offset(50, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      _expectBalanced();

      // 之后的页面仍可正常拖动返回。
      final Route<void> next = await _push(
        tester,
        const Center(child: Text('next')),
      );
      final TestGesture again = await _dragHeld(tester, const Offset(450, 0));
      await again.up();
      await tester.pumpAndSettle();
      expect(next.isActive, isFalse);
      _expectBalanced();
    }

    final Route<void> Function() other = () => MaterialPageRoute<void>(
      builder: (_) => const Scaffold(body: Text('other')),
    );

    testWidgets(
      '程序化 pop',
      (WidgetTester tester) => check(tester, (NavigatorState n, _) => n.pop()),
    );
    testWidgets(
      '替换',
      (WidgetTester tester) => check(
        tester,
        (NavigatorState n, _) => n.pushReplacement<void, void>(other()),
      ),
    );
    testWidgets(
      '直接移除',
      (WidgetTester tester) =>
          check(tester, (NavigatorState n, Route<void> r) => n.removeRoute(r)),
    );
    testWidgets(
      '上面推了新页',
      (WidgetTester tester) =>
          check(tester, (NavigatorState n, _) => n.push<void>(other())),
    );
  });

  testWidgets('减弱动态效果：任意处拖动不生效，iOS 边缘侧滑照旧', (WidgetTester tester) async {
    await tester.pumpWidget(
      _app(
        fushiMaterialPageTransitionsTheme,
        platform: TargetPlatform.iOS,
        reduceMotion: true,
      ),
    );
    await _push(tester, const Center(child: Text('page')));
    await _drag(tester, const Offset(450, 0));
    await tester.pumpAndSettle();
    expect(find.text('page'), findsOneWidget);

    await _drag(tester, const Offset(600, 0), from: const Offset(5, 300));
    await tester.pumpAndSettle();
    expect(find.text('page'), findsNothing);
    _expectBalanced();
  });

  testWidgets('iOS 边缘侧滑在有让手势内容的页面上照旧', (WidgetTester tester) async {
    await tester.pumpWidget(
      _app(fushiApplePageTransitionsTheme, platform: TargetPlatform.iOS),
    );
    await _push(tester, const _OwnsDrag());
    await _drag(tester, const Offset(600, 0), from: const Offset(5, 300));
    await tester.pumpAndSettle();
    expect(find.text('page'), findsNothing);
    _expectBalanced();
  });
}
