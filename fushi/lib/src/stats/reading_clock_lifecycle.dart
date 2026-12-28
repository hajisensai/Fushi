import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:fushi/src/focus/main_window_focus_gate.dart';

/// 小说、PDF、漫画共用的阅读时钟生命周期输入（BUG-892 / BUG-6878）。
///
/// Windows 上 WebView2 子窗取得焦点也会让 Flutter 进入 inactive。此后真正切走
/// 可能没有第二次 inactive，切回也不一定有 resumed，因此必须独立监听主窗。
/// 这里只置生命周期旗，手动暂停、路由遮挡、后台听书仍由各自的时钟门决定。
/// 返回值交给页面的 onTeardown。
VoidCallback watchReadingClockLifecycle({
  required ValueChanged<bool> setStopped,
  required Future<void> Function() flushPosition,
}) {
  final bool useWindow = mainWindowFocusGateApplies;
  bool stopped = false;

  void syncWindow({bool initial = false}) {
    final AppLifecycleState? state = WidgetsBinding.instance.lifecycleState;
    final bool next =
        !mainWindowForegroundNotifier.value ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    if (next == stopped) return;
    stopped = next;
    setStopped(next);
    // 后台打开书时先挡住起表，此刻还没有阅读位置可以保存。
    if (next && !initial) unawaited(flushPosition());
  }

  final AppLifecycleListener listener = AppLifecycleListener(
    onStateChange: (AppLifecycleState state) {
      if (useWindow) {
        syncWindow();
      } else if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.inactive) {
        // 其他平台保留原来的信号及暂停前最后一次落盘。
        setStopped(true);
        unawaited(flushPosition());
      } else if (state == AppLifecycleState.resumed) {
        setStopped(false);
      }
    },
  );
  if (useWindow) {
    mainWindowForegroundNotifier.addListener(syncWindow);
    syncWindow(initial: true);
  }
  return () {
    if (useWindow) mainWindowForegroundNotifier.removeListener(syncWindow);
    listener.dispose();
  };
}
