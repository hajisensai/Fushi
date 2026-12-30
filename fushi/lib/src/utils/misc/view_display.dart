import 'dart:ui' show Display, FlutterView, Size;

/// 拿不到显示器刷新率时按它算。
const double kFallbackDisplayRefreshRate = 60;

/// [view] 所在的显示器；引擎的显示器表里没有它时退到已知显示器里最大的一块，一块都
/// 不知道时为 null。
///
/// 🔴 读「窗口在哪块显示器上」的唯一入口，别直接读 `FlutterView.display`（守卫
/// `view_display_test.dart`）。那个 getter 只是拿视图的 displayId 去查
/// `PlatformDispatcher.displays`，debug 下 `assert`、release 下直接 `!`；而 Windows
/// 引擎不保证视图的 displayId 一定在表里，查不到就抛。滚轮、状态监测、WebView 都因此
/// 整段失效过（BUG-6232、BUG-4127）。
///
/// 视图的 displayId 没有公开读法，没法先查再读，所以只能接住这一个 getter 自己的两种
/// 「查不到」（debug 的 [AssertionError]、release 的空断言 [TypeError]）；别的异常照常抛。
Display? displayOfView(FlutterView view) {
  try {
    return view.display;
  } on AssertionError {
    return _largestDisplay(view.platformDispatcher.displays);
  } on TypeError {
    return _largestDisplay(view.platformDispatcher.displays);
  }
}

/// [view] 所在显示器的刷新率（Hz）；没有视图、没有显示器或读数无效（0 / 非有限）时为
/// [kFallbackDisplayRefreshRate]。
double displayRefreshRateOfView(FlutterView? view) {
  final double? rate = view == null ? null : displayOfView(view)?.refreshRate;
  return rate != null && rate.isFinite && rate > 0
      ? rate
      : kFallbackDisplayRefreshRate;
}

/// [view] 所在显示器的物理像素尺寸；不知道时为 [Size.zero]。
Size displaySizeOfView(FlutterView view) =>
    displayOfView(view)?.size ?? Size.zero;

Display? _largestDisplay(Iterable<Display> displays) {
  Display? largest;
  double largestArea = -1;
  for (final Display display in displays) {
    final double area = display.size.width * display.size.height;
    if (area > largestArea) {
      largest = display;
      largestArea = area;
    }
  }
  return largest;
}
