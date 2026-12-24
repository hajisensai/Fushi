// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/smooth_wheel_scroll.dart';

import '../../helpers/source_corpus.dart';

/// BUG-2834（接替 BUG-1960 / BUG-2009 的控制器守卫）：全 app 鼠标滚轮无极滚动。
///
/// 全仓只有根部 [SmoothWheelScrollScope] **一套**滚轮处理：它不挑控制器，普通
/// [ScrollController]、甚至没写控制器的 ListView（Scrollable 内部写死的
/// `ScrollController()`）都由它补间。别再给某个滚动区另起特制控制器拦
/// `pointerScroll`——两层同时在场就是两套阈值与策略。
///
/// 🔴 BUG-2009：只补插值、不改距离。每条距离断言都是 1:1。
void main() {
  final bool fineDeltaStaysNative = Platform.isWindows || Platform.isLinux;

  Widget scoped(Widget home) => MaterialApp(
    builder: (BuildContext context, Widget? child) =>
        SmoothWheelScrollScope(child: child!),
    home: home,
  );

  Widget buildList(ScrollController? controller) => scoped(
    ListView(
      controller: controller,
      children: const <Widget>[SizedBox(height: 30000)],
    ),
  );

  /// 发一次滚轮事件并只推进一帧。
  ///
  /// 🔴 **手势内的连续事件必须用这个，不能用 `pumpAndSettle`**：settle 会把假时钟
  /// 推过 200ms 的手势静默窗，每一次事件都成了「新手势」，「手势内锁定」测不到。
  Future<void> tick(WidgetTester tester, double delta) async {
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: const Offset(20, 20),
        scrollDelta: Offset(0, delta),
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }

  /// 判据按物理像素（BUG-2867）；测试视图默认 DPR 3.0。细 delta 用例把 DPR 设成 1，
  /// 让「12 逻辑 px」就是高精度滚轮 1/8 档的 12 物理 px。
  void atDevicePixelRatio(WidgetTester tester, double dpr) {
    tester.view.devicePixelRatio = dpr;
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('粗滚轮一档走满系统给的距离（120 → 120）', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildList(controller));

    await tick(tester, 120);
    await tester.pumpAndSettle();

    expect(controller.offset, 120);
  });

  testWidgets('粗滚轮分帧到达，不是单帧瞬移', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildList(controller));

    // tick 里那一帧只把 Ticker 起起来（首帧 elapsed 恒为 0），再推进 40ms 才落在
    // 动画中途。
    await tick(tester, 120);
    await tester.pump(const Duration(milliseconds: 40));

    expect(
      controller.offset,
      allOf(greaterThan(0.0), lessThan(120.0)),
      reason: '粗滚轮应在多帧内逐步到达目标（全平台，含 macOS）',
    );
    await tester.pumpAndSettle();
    expect(controller.offset, 120);
  });

  testWidgets('没写控制器的 ListView 一样补间（根部一处接住所有滚动区）', (WidgetTester tester) async {
    await tester.pumpWidget(buildList(null));
    final ScrollPosition position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;

    await tick(tester, 120);
    await tester.pump(const Duration(milliseconds: 40));
    expect(position.pixels, allOf(greaterThan(0.0), lessThan(120.0)));
    await tester.pumpAndSettle();
    expect(position.pixels, 120);
  });

  testWidgets('没有 SmoothWheelScrollScope 时是 Flutter 原生单帧跳（对照组）', (
    WidgetTester tester,
  ) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ListView(
          controller: controller,
          children: const <Widget>[SizedBox(height: 30000)],
        ),
      ),
    );

    await tick(tester, 120);
    expect(controller.offset, 120, reason: '对照组证明上面的补间来自本层');
  });

  testWidgets('每一档的第一帧就有位移（无空帧）', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildList(controller));

    await tester.sendEventToBinding(
      const PointerScrollEvent(
        position: Offset(20, 20),
        scrollDelta: Offset(0, 120),
      ),
    );
    await tester.pump(); // 事件后的第一帧
    expect(controller.offset, greaterThan(0.0), reason: '第一帧原地不动 = 每档一顿');
    expect(controller.offset, lessThan(120.0));
    await tester.pumpAndSettle();
    expect(controller.offset, 120);
  });

  testWidgets('连拨时速度连续：不再每档冲刺再刹车（锯齿）', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildList(controller));

    // 每 48ms 一档（3 帧），共 12 档；记录每帧位移。
    final List<double> perFrame = <double>[];
    double last = controller.offset;
    for (int i = 0; i < 12; i++) {
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(20, 20),
          scrollDelta: Offset(0, 100),
        ),
      );
      for (int f = 0; f < 3; f++) {
        await tester.pump(const Duration(milliseconds: 16));
        perFrame.add(controller.offset - last);
        last = controller.offset;
      }
    }
    // 前几档是加速段，取稳态（后半段）比较帧间速度起伏。
    final List<double> steady = perFrame.sublist(perFrame.length ~/ 2);
    final double lo = steady.reduce((double a, double b) => a < b ? a : b);
    final double hi = steady.reduce((double a, double b) => a > b ? a : b);
    expect(lo, greaterThan(0.0));
    expect(lo / hi, greaterThan(0.75), reason: '稳态帧速起伏过大：$steady');
    await tester.pumpAndSettle();
    expect(controller.offset, 1200, reason: '距离 1:1（BUG-2009）');
  });

  group('WheelGlideSimulation', () {
    test('单调、不过冲、落点精确', () {
      for (final double v in <double>[0, 500, 2000, 100000]) {
        final WheelGlideSimulation sim = WheelGlideSimulation(
          from: 10,
          to: 110.3,
          startVelocity: v,
        );
        double prev = sim.x(0);
        for (double t = 0; t <= 0.3; t += 0.004) {
          final double x = sim.x(t);
          expect(x, greaterThanOrEqualTo(prev - 1e-9));
          expect(x, lessThanOrEqualTo(110.3));
          prev = x;
        }
        expect(sim.x(1), 110.3);
        expect(sim.isDone(1), isTrue);
      }
    });

    test('接续速度：起步初速等于传入速度（在上下限之间时）', () {
      const double t = 0.24;
      final WheelGlideSimulation sim = WheelGlideSimulation(
        from: 0,
        to: 300,
        startVelocity: 2.7 * 300 / t,
      );
      expect(sim.dx(0), closeTo(2.7 * 300 / t, 1e-6));
    });

    test('lead 让时间轴前移', () {
      final WheelGlideSimulation sim = WheelGlideSimulation(
        from: 0,
        to: 100,
        startVelocity: 0,
        lead: const Duration(milliseconds: 16),
      );
      expect(sim.x(0), greaterThan(0.0));
    });
  });

  testWidgets('连拨同向从未到达的目标累加，不吃距离', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildList(controller));

    await tick(tester, 120);
    await tick(tester, 120);
    await tick(tester, 120);
    await tester.pumpAndSettle();

    expect(controller.offset, 360);
  });

  testWidgets('快速甩滚轮：画面最多落后 kWheelMaxLagSteps 档，松手后一段滑行内停稳、距离不丢', (
    WidgetTester tester,
  ) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildList(controller));

    // 自由滚轮甩一下：8ms 一档、连续 30 档（远快于一段滑行能消化的速度）。
    for (int i = 0; i < 30; i++) {
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(20, 20),
          scrollDelta: Offset(0, 100),
        ),
      );
      await tester.pump(const Duration(milliseconds: 8));
      // 任何时刻画面都不落后输入超过两档（输入已累计到 (i+1)×100）。
      expect(
        controller.offset,
        greaterThanOrEqualTo((i + 1) * 100 - kWheelMaxLagSteps * 100 - 1e-6),
        reason: '第 ${i + 1} 档后画面落后过多：${controller.offset}',
      );
    }
    // 松手后至多一段滑行（+1 帧余量）就停在终点，而不是攒着慢慢放。
    await tester.pump(kDesktopWheelScrollDuration);
    await tester.pump(const Duration(milliseconds: 16));
    expect(controller.offset, 3000, reason: '距离 1:1（BUG-2009）');
    expect(controller.position.isScrollingNotifier.value, isFalse);
  });

  testWidgets('反拨从当前视觉位置起步', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildList(controller));
    controller.jumpTo(1000);
    await tester.pump(const Duration(milliseconds: 400));

    await tick(tester, 120);
    await tester.pump(const Duration(milliseconds: 40));
    final double mid = controller.offset;
    expect(mid, allOf(greaterThan(1000.0), lessThan(1120.0)));
    await tick(tester, -120);
    await tester.pumpAndSettle();

    // 落点对齐物理像素格（BUG-4842）：与「当前视觉位置 − 一档」差不到半个物理像素。
    final double dpr = tester.view.devicePixelRatio;
    expect(controller.offset, closeTo(mid - 120, 0.5 / dpr + 1e-9));
    final double px = controller.offset * dpr;
    expect((px - px.roundToDouble()).abs(), lessThan(1e-6));
  });

  testWidgets('200% 缩放：Windows 默认一档只有 50 逻辑 px，照样补间（BUG-2867）', (
    WidgetTester tester,
  ) async {
    // Windows 引擎一档 = 行数 × 100/3 物理 px（默认 3 行 = 100），框架除以 DPR 2
    // 后只剩 50。旧判据「逻辑 px >= 80」把它当成触控板，补间从未生效。
    atDevicePixelRatio(tester, 2.0);
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildList(controller));

    await tick(tester, 50);
    await tester.pump(const Duration(milliseconds: 40));
    expect(
      controller.offset,
      allOf(greaterThan(0.0), lessThan(50.0)),
      reason: '高 DPI 下的粗滚轮也必须分帧到达',
    );
    await tester.pumpAndSettle();
    expect(controller.offset, 50, reason: '距离 1:1 不变（BUG-2009）');
  });

  testWidgets('200% 缩放 + 每次滚动 1 行：一档 16.5 逻辑 px 仍补间（BUG-2867）', (
    WidgetTester tester,
  ) async {
    atDevicePixelRatio(tester, 2.0);
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildList(controller));

    await tick(tester, 16.5); // 引擎 1 行 = int(33.3) = 33 物理 px
    await tester.pump(const Duration(milliseconds: 40));
    expect(controller.offset, allOf(greaterThan(0.0), lessThan(16.5)));
    await tester.pumpAndSettle();
    expect(controller.offset, 16.5);
  });

  testWidgets('200% 缩放下高精度滚轮 1/8 档仍同步 1:1（BUG-2867）', (
    WidgetTester tester,
  ) async {
    atDevicePixelRatio(tester, 2.0);
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildList(controller));

    await tick(tester, 6.25); // 12.5 物理 px
    if (fineDeltaStaysNative) expect(controller.offset, 6.25);
    await tester.pumpAndSettle();
    expect(controller.offset, 6.25);
  });

  testWidgets('细 delta 开头的手势整段保持同步 1:1', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    atDevicePixelRatio(tester, 1.0);
    await tester.pumpWidget(buildList(controller));

    await tick(tester, 12);
    await tick(tester, 120);
    if (fineDeltaStaysNative) {
      expect(controller.offset, 132, reason: '细指针手势整段同步到位，无补间拖尾');
    }
    await tester.pumpAndSettle();
    expect(controller.offset, 132);
  });

  testWidgets('粗滚轮手势里的小尾帧不得走同步路径掐断动画', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    atDevicePixelRatio(tester, 1.0);
    await tester.pumpWidget(buildList(controller));

    await tick(tester, 120);
    await tester.pump(const Duration(milliseconds: 40));
    await tick(tester, 12);
    await tester.pumpAndSettle();

    expect(controller.offset, 132);
  });

  testWidgets('静默超过 200ms 后重新分类（滚轮之后换高精度设备）', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    atDevicePixelRatio(tester, 1.0);
    await tester.pumpWidget(buildList(controller));

    await tick(tester, 120);
    await tester.pumpAndSettle();
    expect(controller.offset, 120);
    await tester.pump(const Duration(milliseconds: 400));

    await tick(tester, 12);
    if (fineDeltaStaysNative) expect(controller.offset, 132);
    await tester.pumpAndSettle();
    expect(controller.offset, 132);
  });

  testWidgets('惯性取消立刻清掉分类且不丢已拨出的距离', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    atDevicePixelRatio(tester, 1.0);
    await tester.pumpWidget(buildList(controller));

    // 🔴 惯性取消是独立的 PointerScrollInertiaCancelEvent，不是 scrollDelta 0。
    await tick(tester, 120);
    await tester.pump(const Duration(milliseconds: 40)); // 动画还在飞
    await tester.sendEventToBinding(
      const PointerScrollInertiaCancelEvent(position: Offset(20, 20)),
    );
    await tester.pump(const Duration(milliseconds: 16));
    expect(controller.offset, 120, reason: '取消停的是动画，不是已拨出去的距离');

    await tick(tester, 12);
    if (fineDeltaStaysNative) expect(controller.offset, 132);
    await tester.pumpAndSettle();
    expect(controller.offset, 132);
  });

  testWidgets('钳到可滚动范围内，不越界', (WidgetTester tester) async {
    final ScrollController controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(buildList(controller));

    for (int i = 0; i < 400; i++) {
      await tick(tester, 120);
    }
    await tester.pumpAndSettle();

    expect(controller.offset, controller.position.maxScrollExtent);
    expect(controller.offset, greaterThan(0));
  });

  testWidgets('PageView 等吸附式滚动保持原生（物理已接管）', (WidgetTester tester) async {
    final PageController controller = PageController();
    addTearDown(controller.dispose);
    final List<double> seen = <double>[];
    controller.addListener(() => seen.add(controller.offset));
    await tester.pumpWidget(
      scoped(
        PageView(
          controller: controller,
          children: const <Widget>[
            SizedBox.expand(),
            SizedBox.expand(),
            SizedBox.expand(),
          ],
        ),
      ),
    );

    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: const Offset(20, 20),
        scrollDelta: const Offset(120, 0),
      ),
    );
    await tester.pumpAndSettle();
    // 本层不插手：吸附模拟从 Flutter 落点单调走向某一页；本层若插手会先拉回
    // 起点 0 再补间回去，序列就不再单调。
    expect(seen, isNotEmpty);
    final bool rising = seen.last >= seen.first;
    for (int i = 1; i < seen.length; i++) {
      expect(
        rising ? seen[i] >= seen[i - 1] : seen[i] <= seen[i - 1],
        isTrue,
        reason: 'offset 序列 $seen 不单调：吸附被本层拉回再补间',
      );
    }
  });

  testWidgets('裁决期间被联动的跟随者不被误动（只认指针下的滚动区）', (WidgetTester tester) async {
    final ScrollController leader = ScrollController();
    final ScrollController follower = ScrollController();
    addTearDown(leader.dispose);
    addTearDown(follower.dispose);
    leader.addListener(() {
      if (follower.hasClients) follower.jumpTo(leader.offset);
    });
    await tester.pumpWidget(
      scoped(
        Row(
          children: <Widget>[
            Expanded(
              child: ListView(
                controller: leader,
                children: const <Widget>[SizedBox(height: 30000)],
              ),
            ),
            Expanded(
              child: ListView(
                controller: follower,
                children: const <Widget>[SizedBox(height: 30000)],
              ),
            ),
          ],
        ),
      ),
    );

    await tick(tester, 120);
    await tester.pump(const Duration(milliseconds: 40));
    expect(leader.offset, allOf(greaterThan(0.0), lessThan(120.0)));
    expect(follower.offset, leader.offset, reason: '跟随者照常跟随领头者');
    await tester.pumpAndSettle();
    expect(leader.offset, 120);
    expect(follower.offset, 120);
  });

  group('WheelScrollForwarder（游戏捕获工作台：任意位置滚轮滚台词列表）', () {
    Widget buildWorkbench(ScrollController controller) => scoped(
      WheelScrollForwarder(
        controller: controller,
        child: Column(
          children: <Widget>[
            // 非滚动区（状态卡 / 筛选行）：不接滚轮。
            const SizedBox(height: 200, child: Text('overview')),
            Expanded(
              child: ListView(
                controller: controller,
                children: const <Widget>[SizedBox(height: 30000)],
              ),
            ),
          ],
        ),
      ),
    );

    Future<void> wheelAt(WidgetTester tester, Offset at, double delta) async {
      await tester.sendEventToBinding(
        PointerScrollEvent(position: at, scrollDelta: Offset(0, delta)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }

    testWidgets('指针在非滚动区：转给列表，并照常分帧补间', (WidgetTester tester) async {
      final ScrollController controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(buildWorkbench(controller));

      await wheelAt(tester, const Offset(20, 100), 120);
      await tester.pump(const Duration(milliseconds: 40));
      expect(
        controller.offset,
        allOf(greaterThan(0.0), lessThan(120.0)),
        reason: '转发的滚动也要走根部补间，不能单帧瞬移',
      );
      await tester.pumpAndSettle();
      expect(controller.offset, 120);
    });

    testWidgets('指针在列表上：列表自己接，不重复滚两份', (WidgetTester tester) async {
      final ScrollController controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(buildWorkbench(controller));

      await wheelAt(tester, const Offset(20, 400), 120);
      await tester.pumpAndSettle();
      expect(controller.offset, 120);
    });

    testWidgets('列表已在顶端时往上滚：不登记、不动', (WidgetTester tester) async {
      final ScrollController controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(buildWorkbench(controller));

      await wheelAt(tester, const Offset(20, 100), -120);
      await tester.pumpAndSettle();
      expect(controller.offset, 0);
    });
  });

  test('主 app 与弹窗词典的根部都挂了本层', () {
    for (final String path in <String>[
      'lib/app_main.dart',
      'lib/popup_main.dart',
    ]) {
      expect(
        File(path).readAsStringSync(),
        contains('SmoothWheelScrollScope('),
        reason: '$path 的 MaterialApp builder 必须包 SmoothWheelScrollScope',
      );
    }
  });

  test('不得复活按控制器逐个接线的平行滚轮实现', () {
    for (final SourceFile f in dartSourcesUnder('lib')) {
      final String src = f.text;
      expect(
        src.contains('class FushiScrollController') ||
            src.contains('void pointerScroll('),
        isFalse,
        reason: '${f.path}：滚轮平滑只在 SmoothWheelScrollScope 一处',
      );
    }
  });

  test('wheel landing offsets snap to the physical pixel grid (BUG-4842)', () {
    // 1.75 × 界面缩放 1.0051：一档 57.14 逻辑 px 原本落在 100.51 物理 px。
    const double k = 1.75 * 1.0051;
    final double snapped = snapScrollOffsetToDevicePixels(
      100 / 1.75,
      physicalPixelsPerUnit: k,
    );
    final double px = snapped * k;
    expect((px - px.roundToDouble()).abs(), lessThan(1e-9));
    expect((px - 100 / 1.75 * k).abs(), lessThanOrEqualTo(0.5));
    // 拿不到变换（旋转 / 不在树上）时原样返回。
    expect(
      snapScrollOffsetToDevicePixels(12.34, physicalPixelsPerUnit: null),
      12.34,
    );
  });

  group('BUG-6232 滚轮失效排查：状态机排除与零副作用诊断', () {
    setUp(() => SmoothWheelScrollDiagnostics.instance.resetForTest());
    tearDown(() => SmoothWheelScrollDiagnostics.instance.resetForTest());

    testWidgets('排除路径 1：补间飞行中切页销毁旧 ListView，新页面滚轮立即可用', (
      WidgetTester tester,
    ) async {
      final ValueNotifier<int> page = ValueNotifier<int>(0);
      final ScrollController pageA = ScrollController();
      final ScrollController pageB = ScrollController();
      addTearDown(page.dispose);
      addTearDown(pageA.dispose);
      addTearDown(pageB.dispose);

      await tester.pumpWidget(
        scoped(
          ValueListenableBuilder<int>(
            valueListenable: page,
            builder: (BuildContext context, int index, Widget? _) {
              return ListView(
                key: ValueKey<int>(index),
                controller: index == 0 ? pageA : pageB,
                children: const <Widget>[SizedBox(height: 30000)],
              );
            },
          ),
        ),
      );

      // 页面 A 拨滚轮进入补间飞行中，未等落定立即切到页面 B（销毁 A 的 ScrollPosition）。
      await tick(tester, 120);
      await tester.pump(const Duration(milliseconds: 32));
      expect(pageA.offset, greaterThan(0));

      page.value = 1;
      await tester.pump();
      expect(pageA.hasClients, isFalse);
      expect(pageB.hasClients, isTrue);

      // 页面 B 滚轮立即生效，不受 A 销毁残留影响。
      await tick(tester, 120);
      await tester.pumpAndSettle();
      expect(pageB.offset, 120);
      expect(SmoothWheelScrollScope.isRewinding, isFalse);
    });

    testWidgets('排除路径 2：补间飞行中被拖动滚动条（jumpTo）打断后，后续滚轮恢复正常', (
      WidgetTester tester,
    ) async {
      final ScrollController controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        scoped(
          ListView(
            controller: controller,
            children: const <Widget>[SizedBox(height: 30000)],
          ),
        ),
      );

      await tick(tester, 120);
      await tester.pump(const Duration(milliseconds: 32));
      // 模拟拖动滚动条直接 jumpTo 跳转。
      controller.jumpTo(500);
      await tester.pump(const Duration(milliseconds: 16));
      expect(controller.offset, 500);

      // 再次拨滚轮应从 500 正常推进到 620。
      await tick(tester, 120);
      await tester.pumpAndSettle();
      expect(controller.offset, 620);
    });

    testWidgets('排除路径 3：快速正反连拨叠加惯性取消后，状态机不卡死', (WidgetTester tester) async {
      final ScrollController controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        scoped(
          ListView(
            controller: controller,
            children: const <Widget>[SizedBox(height: 30000)],
          ),
        ),
      );

      for (int i = 0; i < 4; i++) {
        await tick(tester, 120);
        await tester.pump(const Duration(milliseconds: 16));
        await tick(tester, -120);
        await tester.pump(const Duration(milliseconds: 16));
        await tester.sendEventToBinding(
          const PointerScrollInertiaCancelEvent(position: Offset(20, 20)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      final double settled = controller.offset;

      await tick(tester, 240);
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(settled + 240, 1.0));
      expect(SmoothWheelScrollScope.isRewinding, isFalse);
    });

    testWidgets(
      '复现对照：TickerMode 静音时滚轮与 animateTo 均无法推进，而 jumpTo 仍可用且诊断环立即标记 tickerMuted',
      (WidgetTester tester) async {
        final ScrollController controller = ScrollController();
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          TickerMode(
            enabled: false,
            child: scoped(
              ListView(
                controller: controller,
                children: const <Widget>[SizedBox(height: 30000)],
              ),
            ),
          ),
        );

        // 1) 滚轮：DrivenScrollActivity 依赖 ticker，静音下被拉回起点后不再推进。
        await tick(tester, 120);
        await tester.pump(const Duration(milliseconds: 120));
        expect(controller.offset, 0);

        // 2) 键盘 PageDown（animateTo）同样依赖 ticker，静音下无法推进。
        final Future<void> pageDown = controller.animateTo(
          300,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(controller.offset, 0);

        // 3) 拖动滚动条（jumpTo / DragScrollActivity）不依赖 ticker，仍可正常移动。
        controller.jumpTo(400);
        await tester.pump();
        expect(controller.offset, 400);
        await pageDown;

        // 4) 诊断环清晰记录了 tickerMuted=true 与 ease_started，便于现场日志归因。
        final List<String> lines = SmoothWheelScrollDiagnostics.instance
            .snapshotLines();
        expect(lines, isNotEmpty);
        expect(lines.first, contains('tickerMuted=true'));
        expect(lines.any((String l) => l.contains('ease_started')), isTrue);
      },
    );

    testWidgets('诊断读 TickerMode 不登记依赖：滚过之后翻转 TickerMode，ScrollPosition 仍是同一个', (
      WidgetTester tester,
    ) async {
      final ValueNotifier<bool> ticking = ValueNotifier<bool>(true);
      final ScrollController controller = ScrollController();
      addTearDown(ticking.dispose);
      addTearDown(controller.dispose);
      final Widget list = ListView(
        controller: controller,
        children: const <Widget>[SizedBox(height: 30000)],
      );
      await tester.pumpWidget(
        scoped(
          ValueListenableBuilder<bool>(
            valueListenable: ticking,
            builder: (BuildContext context, bool enabled, Widget? child) =>
                TickerMode(enabled: enabled, child: child!),
            child: list,
          ),
        ),
      );

      await tick(tester, 120);
      await tester.pumpAndSettle();
      expect(controller.offset, 120);
      final ScrollPosition position = controller.position;

      ticking.value = false;
      await tester.pump();
      ticking.value = true;
      await tester.pump();
      expect(controller.position, same(position));
    });

    testWidgets('零副作用诊断环记录完整滚轮生命周期（resolving → ease_started → ease_done）', (
      WidgetTester tester,
    ) async {
      final ScrollController controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        scoped(
          ListView(
            controller: controller,
            children: const <Widget>[SizedBox(height: 30000)],
          ),
        ),
      );

      expect(SmoothWheelScrollDiagnostics.instance.snapshotLines(), isEmpty);
      await tick(tester, 120);
      await tester.pumpAndSettle();
      expect(controller.offset, 120);

      final List<String> lines = SmoothWheelScrollDiagnostics.instance
          .snapshotLines();
      expect(lines.first, contains('activeEases=0'));
      expect(lines.first, contains('tickerMuted=false'));
      expect(lines.any((String l) => l.contains('resolving')), isTrue);
      expect(lines.any((String l) => l.contains('ease_started')), isTrue);
      expect(lines.any((String l) => l.contains('ease_done')), isTrue);
    });
  });
}
