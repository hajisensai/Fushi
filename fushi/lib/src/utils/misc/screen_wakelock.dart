import 'dart:async';

import 'package:media_kit_video/wakelock.dart';

/// 「保持屏幕常亮」的应用侧入口。
///
/// 平台状态只有一个主人：[Wakelock]（播放器与应用共用，见 media_kit_video 的 PATCHES.md）。
/// 谁需要常亮谁持有一个 [Wakelock]，只声明自己的需要与释放；合并、去重、串行下发和失败
/// 兜底都在它那里，全仓不再有第二处直接调 `WakelockPlus`。
///
/// 从前是各处直接开 / 关同一个全局状态：开书时 openMedia 与阅读器各开一次，Linux 插件
/// 只记得住最后一个抑制凭据，关书只放掉一个，系统直到退出 Fushi 都不再锁屏。
///
/// 媒体页（阅读器 / 漫画 / PDF / 视频）的常亮归**打开它的那条路由**：路由结束（返回、被
/// 替换、被移除）就释放，不依赖页面自己记得收尾。
final class MediaSessionWakelock {
  MediaSessionWakelock._();

  static final List<MediaSessionWakelock> _open = <MediaSessionWakelock>[];

  final Wakelock _wakelock = Wakelock();

  /// 开一段会话，活到 [routeClosed]（`Navigator.push` 返回的 future）完成。
  static void holdUntilClosed(
    Future<Object?> routeClosed, {
    required bool enable,
  }) {
    final MediaSessionWakelock session = MediaSessionWakelock._();
    _open.add(session);
    session._apply(enable);
    unawaited(routeClosed.whenComplete(session._end));
  }

  /// 最上面那段会话（当前阅读器）改要 / 不要常亮，用于本书单独的设置。没有打开的媒体时
  /// 什么也不做。
  static void setCurrent({required bool enable}) {
    if (_open.isNotEmpty) _open.last._apply(enable);
  }

  /// 全局「保持屏幕常亮」改了：所有打开着的媒体跟着变。没有打开的媒体时什么也不做——设置
  /// 页自己不需要常亮，下次打开媒体时会按新值申请。
  static void setAll({required bool enable}) {
    for (final MediaSessionWakelock session in _open) {
      session._apply(enable);
    }
  }

  void _apply(bool enable) => enable ? _wakelock.enable() : _wakelock.disable();

  void _end() {
    _open.remove(this);
    _wakelock.disable();
  }
}

/// [body] 跑着的时候保持屏幕常亮（长时间导入）。
Future<T> keepScreenAwakeWhile<T>(Future<T> Function() body) async {
  final Wakelock wakelock = Wakelock()..enable();
  try {
    return await body();
  } finally {
    wakelock.disable();
  }
}

/// 启动时把平台状态对齐到「没人需要常亮」：Android 热重启等情况下，上一个 isolate 设的
/// 常亮可能还在窗口上。
void syncScreenWakelockAtStartup() => Wakelock.sync();
