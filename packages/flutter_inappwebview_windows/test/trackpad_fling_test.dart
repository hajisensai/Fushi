import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_inappwebview_windows/src/in_app_webview/custom_platform_view.dart';
import 'package:flutter_inappwebview_windows/src/in_app_webview/trackpad_gesture_router.dart';
import 'package:material_ui/material_ui.dart';

/// 反馈 2026-10-19：Windows 笔记本触控板在查词弹窗里滚动「卡卡的」，浏览器扩展里的
/// 同一份弹窗就不卡。引擎在惯性阶段不发 PanZoomUpdate，WebView 侧此前也不续惯性，
/// 松手即急停；Chromium 在浏览器里会把惯性继续作为滚轮发给页面。
void main() {
  group('TrackpadFling（纯逻辑）', () {
    test('慢速抬手不起惯性', () {
      expect(TrackpadFling.fromVelocity(const Offset(0, 10)), isNull);
      expect(TrackpadFling.fromVelocity(Offset.zero), isNull);
    });

    test('惯性增量与平移同号、逐帧递减、有限时间内结束', () {
      final TrackpadFling fling = TrackpadFling.fromVelocity(
        const Offset(0, -1500),
      )!;
      final List<double> deltas = <double>[];
      Duration t = Duration.zero;
      while (true) {
        t += const Duration(milliseconds: 16);
        final Offset? d = fling.step(t);
        if (d == null) break;
        deltas.add(d.dy);
        expect(t, lessThan(const Duration(seconds: 10)), reason: '惯性必须会停');
      }
      expect(deltas.length, greaterThan(10), reason: '松手后持续若干帧');
      expect(deltas.every((double d) => d <= 0), isTrue, reason: '方向与手指平移一致');
      expect(deltas.first.abs(), greaterThan(deltas.last.abs()), reason: '减速');
      final double total = deltas.fold(0, (double a, double b) => a + b);
      expect(total, lessThan(-50), reason: '惯性要带出可感知的距离');
    });

    test('超大速度按 kMaxFlingVelocity 截断', () {
      final TrackpadFling capped = TrackpadFling.fromVelocity(
        const Offset(0, 1e6),
      )!;
      final TrackpadFling max = TrackpadFling.fromVelocity(
        const Offset(0, kMaxFlingVelocity),
      )!;
      const Duration t = Duration(milliseconds: 16);
      expect(capped.step(t)!.dy, closeTo(max.step(t)!.dy, 1e-6));
    });

    test('纯事件时间戳估算速度：Windows DirectManipulation 抬手延迟 75ms 或主线程卡顿均不归零', () {
      final TrackpadVelocityTracker tracker = TrackpadVelocityTracker()
        ..reset(Duration.zero);
      for (int i = 1; i <= 8; i++) {
        tracker.addPosition(
          Duration(milliseconds: 8 * i),
          Offset(0, -16.0 * i),
        );
      }
      // 模拟 DirectManipulation RUNNING -> INERTIA 抬手切换耗时 75ms（64ms -> 139ms），
      // 旧版 Flutter VelocityTracker（40ms 挂钟断崖）与 50ms 停手阈值都会误判成 0。
      final Offset velocity = tracker.velocityAt(
        const Duration(milliseconds: 139),
      );
      expect(velocity.dy, closeTo(-2000.0, 1.0));
      expect(TrackpadFling.fromVelocity(velocity), isNotNull);
    });
  });

  group('CustomPlatformView 接线', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const MethodChannel manager = MethodChannel(
      'com.pichillilorenzo/flutter_inappwebview_manager',
    );
    const MethodChannel view = MethodChannel(
      'com.pichillilorenzo/custom_platform_view_7',
    );
    final List<List<double>> scrolls = <List<double>>[];
    final List<List<double>> cursors = <List<double>>[];

    setUp(() {
      scrolls.clear();
      cursors.clear();
      final TestDefaultBinaryMessenger messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(manager, (MethodCall call) async {
        if (call.method == 'createInAppWebView') return 7;
        return null;
      });
      messenger.setMockMethodCallHandler(view, (MethodCall call) async {
        if (call.method == 'setScrollDelta') {
          final List<Object?> args = call.arguments as List<Object?>;
          scrolls.add(<double>[args[0]! as double, args[1]! as double]);
        } else if (call.method == 'setCursorPos') {
          final List<Object?> args = call.arguments as List<Object?>;
          cursors.add(<double>[args[0]! as double, args[1]! as double]);
        }
        return null;
      });
    });

    tearDown(() {
      final TestDefaultBinaryMessenger messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(manager, null);
      messenger.setMockMethodCallHandler(view, null);
    });

    Future<void> pumpView(WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              height: 300,
              child: CustomPlatformView(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    /// 两指快速上滑 10 帧后抬手（与引擎一样：抬手后不再有 PanZoomUpdate）。
    Future<void> swipe(WidgetTester tester, TestPointer p) async {
      const Offset at = Offset(150, 150);
      tester.binding.handlePointerEvent(p.panZoomStart(at));
      for (int i = 1; i <= 10; i++) {
        tester.binding.handlePointerEvent(
          p.panZoomUpdate(
            at,
            pan: Offset(0, -20.0 * i),
            timeStamp: Duration(milliseconds: 8 * i),
          ),
        );
      }
      tester.binding.handlePointerEvent(
        p.panZoomEnd(timeStamp: const Duration(milliseconds: 88)),
      );
    }

    testWidgets('两指快滑抬手后继续向页面补发同向滚动', (WidgetTester tester) async {
      await pumpView(tester);
      final TestPointer p = TestPointer(1, PointerDeviceKind.trackpad);
      await swipe(tester, p);
      final int duringGesture = scrolls.length;
      expect(duringGesture, 10);

      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final List<List<double>> inertia = scrolls.sublist(duringGesture);
      expect(inertia, isNotEmpty, reason: '修前抬手即停，这里一条都没有');
      expect(
        inertia.every((List<double> d) => d[1] < 0),
        isTrue,
        reason: '惯性方向与手指平移一致',
      );

      await tester.pumpAndSettle();
    });

    testWidgets('惯性中再次放上两指立即停下', (WidgetTester tester) async {
      await pumpView(tester);
      final TestPointer p = TestPointer(1, PointerDeviceKind.trackpad);
      await swipe(tester, p);
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));

      tester.binding.handlePointerEvent(p.panZoomStart(const Offset(150, 150)));
      final int afterStop = scrolls.length;
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(scrolls.length, afterStop, reason: '新手势开始，惯性不能继续推页面');
      tester.binding.handlePointerEvent(p.panZoomEnd());
      await tester.pumpAndSettle();
    });

    testWidgets('系统惯性取消事件也立即停下', (WidgetTester tester) async {
      await pumpView(tester);
      final TestPointer p = TestPointer(1, PointerDeviceKind.trackpad);
      await swipe(tester, p);
      await tester.pump(const Duration(milliseconds: 16));

      tester.binding.handlePointerEvent(
        const PointerScrollInertiaCancelEvent(
          kind: PointerDeviceKind.trackpad,
          position: Offset(150, 150),
        ),
      );
      final int afterStop = scrolls.length;
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(scrolls.length, afterStop);
    });

    testWidgets('捏合抬手不续惯性', (WidgetTester tester) async {
      await pumpView(tester);
      final TestPointer p = TestPointer(1, PointerDeviceKind.trackpad);
      const Offset at = Offset(150, 150);
      tester.binding.handlePointerEvent(p.panZoomStart(at));
      for (int i = 1; i <= 10; i++) {
        tester.binding.handlePointerEvent(
          p.panZoomUpdate(
            at,
            pan: Offset(0, -20.0 * i),
            scale: 1 + 0.05 * i,
            timeStamp: Duration(milliseconds: 8 * i),
          ),
        );
      }
      tester.binding.handlePointerEvent(
        p.panZoomEnd(timeStamp: const Duration(milliseconds: 88)),
      );
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(scrolls, isEmpty, reason: '捏合全程只发缩放、抬手也不滚动');
    });

    testWidgets('手指在触控板上停稳后再抬起不触发延迟幽灵惯性', (WidgetTester tester) async {
      await pumpView(tester);
      final TestPointer p = TestPointer(1, PointerDeviceKind.trackpad);
      const Offset at = Offset(150, 150);
      tester.binding.handlePointerEvent(p.panZoomStart(at));
      for (int i = 1; i <= 5; i++) {
        tester.binding.handlePointerEvent(
          p.panZoomUpdate(
            at,
            pan: Offset(0, -25.0 * i),
            timeStamp: Duration(milliseconds: 8 * i),
          ),
        );
      }
      // 手指停在触控板上看释义 150ms 后才抬起。
      tester.binding.handlePointerEvent(
        p.panZoomEnd(timeStamp: const Duration(milliseconds: 190)),
      );
      final int atLift = scrolls.length;
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(scrolls.length, atLift, reason: '停稳再抬手不得继续滑出幽灵惯性');
    });

    testWidgets('触控板滚动前同步光标落点，且触摸后鼠标 hover 不再永久停摆', (
      WidgetTester tester,
    ) async {
      await pumpView(tester);
      // 二合一设备先触摸一次 WebView。
      final TestPointer touch = TestPointer(2, PointerDeviceKind.touch);
      tester.binding.handlePointerEvent(touch.down(const Offset(40, 40)));
      tester.binding.handlePointerEvent(touch.up());

      // 随后移动物理触控板光标：hover 必须照常更新光标位置。
      final TestPointer mouse = TestPointer(3, PointerDeviceKind.mouse);
      tester.binding.handlePointerEvent(mouse.hover(const Offset(120, 80)));
      expect(cursors.last, <double>[120, 80]);

      // 弹窗在静止光标下直接开始双指滑动（未先 hover）：PanZoomStart 立即同步落点。
      cursors.clear();
      final TestPointer pad = TestPointer(4, PointerDeviceKind.trackpad);
      tester.binding.handlePointerEvent(
        pad.panZoomStart(const Offset(200, 160)),
      );
      tester.binding.handlePointerEvent(
        pad.panZoomUpdate(const Offset(200, 160), pan: const Offset(0, -18)),
      );
      tester.binding.handlePointerEvent(pad.panZoomEnd());
      expect(cursors, <List<double>>[
        <double>[200, 160],
      ]);
      // DPI 抵消：下发给 native sendScroll 的值已除以 view.devicePixelRatio。
      final double dpr = tester.view.devicePixelRatio;
      expect(scrolls.last[1], closeTo(-18.0 / dpr, 1e-6));
    });

    testWidgets('supportZoom: false 时双指滑动伴随指距抖动全程滚动不误锁捏合', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 300,
              height: 300,
              child: CustomPlatformView(
                creationParams: <String, Object?>{
                  'initialSettings': <String, Object?>{'supportZoom': false},
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final TestPointer pad = TestPointer(5, PointerDeviceKind.trackpad);
      const Offset at = Offset(100, 100);
      tester.binding.handlePointerEvent(pad.panZoomStart(at));
      tester.binding.handlePointerEvent(
        pad.panZoomUpdate(at, pan: const Offset(0, -4), scale: 1.06),
      );
      tester.binding.handlePointerEvent(
        pad.panZoomUpdate(at, pan: const Offset(0, -20), scale: 1.09),
      );
      tester.binding.handlePointerEvent(pad.panZoomEnd());
      expect(scrolls.length, 2, reason: '禁缩放弹窗内两帧都必须作为滚动下发');
    });

    testWidgets('双指滑动中的亚像素落点抖动不重复下发 setCursorPos', (
      WidgetTester tester,
    ) async {
      await pumpView(tester);
      cursors.clear();
      final TestPointer pad = TestPointer(6, PointerDeviceKind.trackpad);
      tester.binding.handlePointerEvent(
        pad.panZoomStart(const Offset(120, 140)),
      );
      tester.binding.handlePointerEvent(
        pad.panZoomUpdate(
          const Offset(120.3, 140.4),
          pan: const Offset(0, -14),
          timeStamp: const Duration(milliseconds: 8),
        ),
      );
      tester.binding.handlePointerEvent(
        pad.panZoomUpdate(
          const Offset(120.6, 140.2),
          pan: const Offset(0, -28),
          timeStamp: const Duration(milliseconds: 16),
        ),
      );
      tester.binding.handlePointerEvent(
        pad.panZoomEnd(timeStamp: const Duration(milliseconds: 24)),
      );
      expect(cursors.length, 1, reason: '仅 PanZoomStart 同步一次光标，中途亚像素抖动不刷 MOVE');
      await tester.pumpAndSettle();
    });

    testWidgets('非零屏幕坐标下的弹窗（Positioned 偏移）不把组件坐标污染进惯性速度，且不混发双轴', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: <Widget>[
              Positioned(
                left: 180,
                top: 260,
                width: 400,
                height: 300,
                child: const CustomPlatformView(
                  creationParams: <String, Object?>{
                    'initialSettings': <String, Object?>{'supportZoom': false},
                  },
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      scrolls.clear();

      // 在偏移 (180, 260) 的弹窗中心 (380, 410) 做一次 64ms 带 18° 横漂的短促双指下滑。
      // 修复前 localPan 把 (-180, -260) 加进首样本，制造出 vx ≈ -1000+ 的幽灵横速并触发
      // WebView2 同帧双轴吞纵向 bug；修复后全程 dx == 0、dy 恒负。
      final TestPointer pad = TestPointer(8, PointerDeviceKind.trackpad);
      const Offset at = Offset(380, 410);
      tester.binding.handlePointerEvent(
        pad.panZoomStart(at, timeStamp: const Duration(milliseconds: 100)),
      );
      for (int i = 1; i <= 8; i++) {
        tester.binding.handlePointerEvent(
          pad.panZoomUpdate(
            at,
            pan: Offset(5.0 * i, -16.0 * i),
            timeStamp: Duration(milliseconds: 100 + 8 * i),
          ),
        );
      }
      tester.binding.handlePointerEvent(
        pad.panZoomEnd(timeStamp: const Duration(milliseconds: 180)),
      );
      for (int i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      expect(scrolls.length, greaterThan(12));
      for (final List<double> call in scrolls) {
        expect(call[0], 0.0, reason: '纵向导轨内绝不混发横向滚轮');
        expect(call[1], lessThan(0.0), reason: '手指与惯性全程稳定向下滚动');
      }
      await tester.pumpAndSettle();
    });

    testWidgets('45° 自由二维斜滑按帧交错单轴下发，永不同帧混发 dx 与 dy 且总位移守恒', (
      WidgetTester tester,
    ) async {
      await pumpView(tester);
      scrolls.clear();

      final TestPointer pad = TestPointer(9, PointerDeviceKind.trackpad);
      const Offset at = Offset(150, 150);
      tester.binding.handlePointerEvent(
        pad.panZoomStart(at, timeStamp: const Duration(milliseconds: 10)),
      );
      for (int i = 1; i <= 6; i++) {
        tester.binding.handlePointerEvent(
          pad.panZoomUpdate(
            at,
            pan: Offset(10.0 * i, -10.0 * i),
            timeStamp: Duration(milliseconds: 10 + 16 * i),
          ),
        );
      }
      // 停稳抬手（不起惯性），只检验 6 帧 × (10, -10) = (60, -60) 的交错下发与帧末冲刷。
      tester.binding.handlePointerEvent(
        pad.panZoomEnd(timeStamp: const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();

      for (final List<double> call in scrolls) {
        expect(
          call[0] == 0.0 || call[1] == 0.0,
          isTrue,
          reason: '任何单次 setScrollDelta 调用不得同时携带非零 dx 与 dy: $call',
        );
      }
      final double dpr = tester.view.devicePixelRatio;
      final double sumDx = scrolls.fold(0.0, (double s, List<double> c) => s + c[0]);
      final double sumDy = scrolls.fold(0.0, (double s, List<double> c) => s + c[1]);
      expect(sumDx, closeTo(60.0 / dpr, 1e-6));
      expect(sumDy, closeTo(-60.0 / dpr, 1e-6));
    });
  });
}
