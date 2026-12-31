import 'dart:ui' show Display, Size;

import 'package:flutter_test/flutter_test.dart';

/// 引擎 `FlutterView.display` 查不到显示器时的两种抛法。
enum UnlistedDisplayMode {
  /// debug：`assert(_displays.containsKey(displayId))`。
  debugAssert,

  /// release：`_displays[displayId]!`（现场日志里的那一种）。
  releaseNullCheck,
}

/// 窗口所在显示器不在引擎显示器表里的视图（BUG-6232）：读 [display] 与引擎同样抛异常，
/// 其余全部转给 [inner]。
class UnlistedDisplayView extends TestFlutterView {
  UnlistedDisplayView(TestFlutterView inner, {required this.mode})
    : super(
        view: inner,
        platformDispatcher: inner.platformDispatcher,
        display: inner.display,
      );

  final UnlistedDisplayMode mode;

  @override
  TestDisplay get display {
    switch (mode) {
      case UnlistedDisplayMode.debugAssert:
        throw AssertionError('displayId is not in PlatformDispatcher.displays');
      case UnlistedDisplayMode.releaseNullCheck:
        // 真的走一次空断言，异常类型由运行时决定，不在这里写死。
        return const <int, TestDisplay>{}[0]!;
    }
  }
}

/// 尺寸与刷新率由测试给定的显示器。
class FakeDisplay extends Fake implements Display {
  FakeDisplay({required this.size, this.refreshRate = 60});

  @override
  final Size size;

  @override
  final double refreshRate;
}
