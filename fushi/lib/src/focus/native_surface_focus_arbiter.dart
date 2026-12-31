// 原生表面（WebView2 / AppKitView / media_kit 画面）焦点回收的单一实现。
//
// 根因：原生控件在指针手势上可能捕获 **OS** 键盘焦点，而 Flutter 焦点树对此一无
// 所知——Flutter 侧的 `requestFocus` 只在焦点树内部挪节点，视图焦点状态没变时
// 引擎不会对 FlutterView 调 `SetFocus`，按键继续发给那个原生控件。只回收 Flutter
// 这一层的修复会再漏一次（BUG-3704：评分换卡后空格失灵）。
//
// 所以「把焦点收回页面正文」必须是 **Flutter 焦点 + OS 视图焦点** 一起恢复，并且
// 只在一处实现：[PageFocusOwnership.reclaim] 判据放行、Flutter 节点拿到焦点后调用
// [NativeSurfaceFocusArbiter.reclaimViewFocus]，页面不再各写一份
// `requestViewFocusChange`（守卫 `native_surface_focus_guard_test.dart` 禁止在本文件
// 之外出现）。
//
// 建在 `main_window_focus_gate.dart` 的不变量之上：主窗不拥有 OS 焦点时绝不请求
// 视图焦点——Win32 下 `SetFocus(FlutterView)` 会连带激活主窗，把主界面抬到用户正在
// 用的游戏 / 浏览器前面（BUG-1619）。判据与闸门同源：[DesktopForegroundGuard] 现问
// 系统，不照事件记账。
import 'dart:ui' show FlutterView, ViewFocusDirection, ViewFocusState;

import 'package:flutter/widgets.dart';
import 'package:fushi/src/sync/desktop_foreground_guard.dart';

/// 原生表面焦点仲裁：把 OS 键盘焦点交回 Flutter 视图。
///
/// 只负责「OS 视图焦点」这一层；「此刻该不该收回」的页面语义判据仍由各页的
/// [PageFocusOwnership] `canOwn` 决定，本类不重复判断。
abstract final class NativeSurfaceFocusArbiter {
  /// 把 OS 键盘焦点交回 [FlutterView] 的底层请求（测试覆写以观察调用）。
  ///
  /// 生产实现 = `PlatformDispatcher.requestViewFocusChange`，Windows 引擎据此
  /// `SetFocus(FlutterView)`；没有实现视图焦点的嵌入端（Android / iOS）是空操作。
  @visibleForTesting
  static void Function(FlutterView view) requestViewFocus = _requestViewFocus;

  static void _requestViewFocus(FlutterView view) =>
      WidgetsBinding.instance.platformDispatcher.requestViewFocusChange(
        viewId: view.viewId,
        state: ViewFocusState.focused,
        direction: ViewFocusDirection.undefined,
      );

  /// 为 [context] 所在的视图请求 OS 键盘焦点。返回是否真的发起了请求。
  ///
  /// 主窗不在前台（[DesktopForegroundGuard.isMainWindowForeground] 为 false）、
  /// [context] 已卸载或不在任何 [View] 下时不请求。焦点已在 FlutterView 上时
  /// 引擎侧是一次空操作的 `SetFocus`，代价可忽略。
  static bool reclaimViewFocus(BuildContext? context) {
    if (context == null || !context.mounted) return false;
    return reclaimFlutterViewFocus(View.maybeOf(context));
  }

  /// 直接为已持有的 [view] 请求 OS 键盘焦点（供 `State.dispose` 等 context 已失活、
  /// 无法再向上查 [View.maybeOf] 的退场路径使用）。守卫与 [reclaimViewFocus] 同源。
  static bool reclaimFlutterViewFocus(FlutterView? view) {
    if (view == null) return false;
    if (!DesktopForegroundGuard.isMainWindowForeground()) return false;
    requestViewFocus(view);
    return true;
  }
}
