/// 查词弹窗滚轮快捷键（默认 `Alt+滚轮上/下` = 上 / 下一个词条，以及
/// [ShortcutScope.dictionaryPopup] 下所有滚轮绑定）在 Flutter 侧的**唯一**派发口。
///
/// 弹窗外（`LookupDismissBarrier`）与弹窗内（`DictionaryPopupLayer`、Windows / Linux
/// `CustomPlatformView` 拦截器、`DictionaryPopupLayoutView`、`PopupJumpBar`）全部经
/// 本函数按同一张分派计划（[resolveDictionaryPopupWheelAction]）解析并经
/// [GestureBinding.instance.pointerSignalResolver] 认领，保证：
///   1. 指针在弹窗内外行为完全一致；
///   2. 同一次滚轮事件全树最多执行一次（不双触发、不穿透给 WebView 或祖先滚动容器）；
///   3. 无可见弹窗、纯横滚、裸滚轮或未命中绑定时返回 `false`，原有滚动与 Ctrl+滚轮
///      缩放不受影响；
///   4. 命中绑定即认领，不看动作有没有真的切换：已到首 / 尾词条时这一格不滚内容。
///      与弹窗外一致；指针直接进网页的平台（macOS / 移动端）由 popup.js 自己判，
///      切不动时当普通滚动。
library;

import 'package:flutter/gestures.dart'
    show GestureBinding, PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/widgets.dart' show BuildContext;

import 'package:fushi/src/shortcuts/context_menu_trigger.dart'
    show ShortcutBindingScope;
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart'
    show DictionaryPopupGamepadRegistry;
import 'package:fushi/src/shortcuts/input_binding.dart'
    show WheelDirection, activeModifierKeys;
import 'package:fushi/src/shortcuts/shortcut_action.dart' show ShortcutAction;
import 'package:fushi/src/shortcuts/shortcut_surface.dart'
    show ShortcutSurface, WheelShortcutInput;
import 'package:fushi/src/shortcuts/surface_shortcut_dispatch.dart'
    show resolveDictionaryPopupWheelAction, runDictionaryPopupShortcut;

/// 尝试按查词弹窗滚轮绑定消费一次 [PointerScrollEvent]。命中时向
/// [GestureBinding.instance.pointerSignalResolver] 登记执行并返回 `true`；否则
/// 返回 `false`。
bool tryDispatchDictionaryPopupWheelSignal(
  BuildContext context,
  PointerScrollEvent event, {
  required ShortcutSurface? hostSurface,
}) {
  if (DictionaryPopupGamepadRegistry.current == null) return false;
  final WheelDirection? direction = WheelDirection.fromScrollDy(
    event.scrollDelta.dy,
  );
  if (direction == null) return false;
  final ShortcutAction? action = resolveDictionaryPopupWheelAction(
    ShortcutBindingScope.of(context),
    hostSurface,
    WheelShortcutInput(direction, modifiers: activeModifierKeys()),
  );
  if (action == null) return false;
  GestureBinding.instance.pointerSignalResolver.register(
    event,
    (PointerSignalEvent _) => runDictionaryPopupShortcut(action),
  );
  return true;
}
