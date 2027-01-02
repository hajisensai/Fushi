import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_inappwebview_windows/src/in_app_webview/trackpad_gesture_router.dart';

/// BUG-2758：触控板两指捏合（PointerPanZoom 的 scale）此前被整个丢掉、只把
/// 指尖中点的平移当滚动转给 WebView2——漫画条漫里「捏合变成上下滑」。
void main() {
  test('两指滚动（scale 恒 1）只转发平移', () {
    final TrackpadGestureRouter router = TrackpadGestureRouter()..start();
    final TrackpadGestureOutput out = router.update(
      panDelta: const Offset(0, -12),
      scale: 1.0,
    );
    expect(out.kind, TrackpadGestureKind.scroll);
    expect(out.scrollDelta, const Offset(0, -12));
    expect(router.isPinching, isFalse);
  });

  test('scale 越过阈值即判捏合，此后到手势结束不再滚动', () {
    final TrackpadGestureRouter router = TrackpadGestureRouter()..start();
    // 抖动在阈值内：仍是滚动。
    expect(
      router.update(panDelta: const Offset(0, 3), scale: 1.01).kind,
      TrackpadGestureKind.scroll,
    );
    // 越过阈值：交出从手势开始累计的整段比例，起手不丢。
    final TrackpadGestureOutput first = router.update(
      panDelta: const Offset(0, 8),
      scale: 1.05,
    );
    expect(first.kind, TrackpadGestureKind.pinch);
    expect(first.pinchWheelDelta, closeTo(-100 * math.log(1.05), 1e-9));
    // 捏合中的平移（指尖中点移动）一律不转发。
    final TrackpadGestureOutput next = router.update(
      panDelta: const Offset(0, 40),
      scale: 1.05 * 1.1,
    );
    expect(next.kind, TrackpadGestureKind.pinch);
    expect(next.scrollDelta, Offset.zero);
    expect(next.pinchWheelDelta, closeTo(-100 * math.log(1.1), 1e-9));
    // 回到 scale≈1 也仍是捏合（缩回去），不是滚动。
    expect(
      router.update(panDelta: Offset.zero, scale: 1.0).kind,
      TrackpadGestureKind.pinch,
    );
  });

  test('缩小的捏合给正 deltaY（Chromium：exp(-deltaY/100) 即比例）', () {
    final TrackpadGestureRouter router = TrackpadGestureRouter()..start();
    final TrackpadGestureOutput out = router.update(
      panDelta: Offset.zero,
      scale: 0.9,
    );
    expect(out.kind, TrackpadGestureKind.pinch);
    expect(out.pinchWheelDelta, greaterThan(0));
    expect(math.exp(-out.pinchWheelDelta / 100), closeTo(0.9, 1e-9));
  });

  // 反馈 SUsLYAlCJF：scale 是累计值，慢速长距离两指滑动途中两指间距会缓慢漂移。
  // 一旦平移先走过锁定距离，本次手势就是滚动，之后漂移越过阈值也不得改判捏合、
  // 平移不得丢。
  test('已锁定为滚动的慢滑，scale 中途漂移越过阈值仍全部转发平移', () {
    final TrackpadGestureRouter router = TrackpadGestureRouter()..start();
    double forwarded = 0;
    double scale = 1.0;
    for (int i = 0; i < 60; i++) {
      scale += 0.001; // 累计漂移到 1.06，远超 3% 阈值
      final TrackpadGestureOutput out = router.update(
        panDelta: const Offset(0, -1.5),
        scale: scale,
      );
      expect(out.kind, TrackpadGestureKind.scroll, reason: 'tick $i');
      forwarded += out.scrollDelta.dy;
    }
    expect(forwarded, closeTo(-90, 1e-9));
    expect(router.isPinching, isFalse);
  });

  test('平移未走过锁定距离前缩放先越过阈值：仍判捏合', () {
    final TrackpadGestureRouter router = TrackpadGestureRouter()..start();
    expect(
      router.update(panDelta: const Offset(0, 2), scale: 1.0).kind,
      TrackpadGestureKind.scroll,
    );
    expect(
      router.update(panDelta: const Offset(1, 1), scale: 1.04).kind,
      TrackpadGestureKind.pinch,
    );
    expect(router.isPinching, isTrue);
  });

  test('滚动锁只管本次手势：下一次手势的捏合照常识别', () {
    final TrackpadGestureRouter router = TrackpadGestureRouter()..start();
    router.update(
      panDelta: const Offset(0, TrackpadGestureRouter.scrollLockPanDistance),
      scale: 1.0,
    );
    router.update(panDelta: Offset.zero, scale: 1.2);
    expect(router.isPinching, isFalse);
    router.start();
    expect(
      router.update(panDelta: Offset.zero, scale: 1.2).kind,
      TrackpadGestureKind.pinch,
    );
  });

  test('新手势重新分类：上一手势的捏合不延续到下一次两指滚动', () {
    final TrackpadGestureRouter router = TrackpadGestureRouter()..start();
    router.update(panDelta: Offset.zero, scale: 1.2);
    expect(router.isPinching, isTrue);
    router.start();
    expect(
      router.update(panDelta: const Offset(0, -5), scale: 1.0).kind,
      TrackpadGestureKind.scroll,
    );
  });

  test('禁缩放表面（allowPinch: false，如查词弹窗 supportZoom: false）永不误锁成捏合', () {
    final TrackpadGestureRouter router = TrackpadGestureRouter()
      ..start(allowPinch: false);
    final TrackpadGestureOutput first = router.update(
      panDelta: const Offset(0, -3),
      scale: 1.06,
    );
    expect(first.kind, TrackpadGestureKind.scroll);
    expect(first.scrollDelta, const Offset(0, -3));
    expect(router.isPinching, isFalse);
  });

  test('双指自然斜推下滑（带 15°~25° 横向分量）锁定纵向导轨，滤净 dx 避免双轴混发', () {
    final TrackpadGestureRouter router = TrackpadGestureRouter()
      ..start(allowPinch: false);
    double totalDx = 0.0;
    double totalDy = 0.0;
    for (int i = 0; i < 20; i++) {
      final TrackpadGestureOutput out = router.update(
        panDelta: const Offset(0.8, -2.5),
        scale: 1.0,
      );
      expect(out.kind, TrackpadGestureKind.scroll);
      totalDx += out.scrollDelta.dx.abs();
      totalDy += out.scrollDelta.dy;
    }
    expect(totalDx, 0.0);
    expect(totalDy, closeTo(-50.0, 1e-9));
  });

  test('双指横向滑动锁定横向导轨，滤净 dy 抖动', () {
    final TrackpadGestureRouter router = TrackpadGestureRouter()..start();
    double totalDx = 0.0;
    double totalDy = 0.0;
    for (int i = 0; i < 15; i++) {
      final TrackpadGestureOutput out = router.update(
        panDelta: const Offset(-4.0, 0.9),
        scale: 1.0,
      );
      expect(out.kind, TrackpadGestureKind.scroll);
      totalDx += out.scrollDelta.dx;
      totalDy += out.scrollDelta.dy.abs();
    }
    expect(totalDx, closeTo(-60.0, 1e-9));
    expect(totalDy, 0.0);
  });

  test('刻意 45° 对角拖拽进入自由二维平移，锁纵向后持续大幅横拉可破轨解锁', () {
    final TrackpadGestureRouter diag = TrackpadGestureRouter()..start();
    diag.update(panDelta: const Offset(4.0, -4.0), scale: 1.0);
    final TrackpadGestureOutput freeStep = diag.update(
      panDelta: const Offset(3.0, -3.0),
      scale: 1.0,
    );
    expect(freeStep.scrollDelta, const Offset(3.0, -3.0));

    final TrackpadGestureRouter breakout = TrackpadGestureRouter()..start();
    breakout.update(panDelta: const Offset(0.2, -6.0), scale: 1.0);
    // 轻微横抖不破轨
    expect(
      breakout.update(panDelta: const Offset(1.0, -4.0), scale: 1.0).scrollDelta,
      const Offset(0.0, -4.0),
    );
    // 持续大幅横拉满 railBreakoutDistance 后解锁
    TrackpadGestureOutput last = const TrackpadGestureOutput.scroll(Offset.zero);
    for (int i = 0; i < 5; i++) {
      last = breakout.update(panDelta: const Offset(6.0, -1.0), scale: 1.0);
    }
    expect(last.scrollDelta, const Offset(6.0, -1.0));
  });
}
