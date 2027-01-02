import 'package:flutter/services.dart';

/// 悬停查词按住的那个键（设置「悬停查词按键」，偏好 [kHoverLookupModifierPrefKey]）。
/// 阅读器 / 歌词 / 漫画 / 视频字幕 / 字幕列表 / 网页档站点页面共用；「不按键直接悬停」是
/// 另一个开关 `hover_auto_lookup`（两者并存：开了它，按不按键都查）。
///
/// 同一个键在两侧的样子：Flutter 侧 [isPressed]（[HardwareKeyboard]），WebView 页面里是
/// `MouseEvent` 上的 [jsEventFlag]（`e[window.__fushiHoverKey]`）。
enum HoverLookupModifier {
  shift('shift', 'shiftKey', 'Shift', 'Shift'),
  ctrl('ctrl', 'ctrlKey', 'Control', 'Ctrl'),
  alt('alt', 'altKey', 'Alt', 'Alt');

  const HoverLookupModifier(
    this.storageKey,
    this.jsEventFlag,
    this.jsKeyName,
    this.label,
  );

  /// 偏好里存的值。
  final String storageKey;

  /// `MouseEvent` / `KeyboardEvent` 上对应的布尔字段名。
  final String jsEventFlag;

  /// `KeyboardEvent.key`（光标不动、按下这个键的那一刻也查）。
  final String jsKeyName;

  /// 设置里显示的键名（键帽字样，不翻译）。
  final String label;

  bool isPressed([HardwareKeyboard? keyboard]) {
    final HardwareKeyboard kb = keyboard ?? HardwareKeyboard.instance;
    return switch (this) {
      HoverLookupModifier.shift => kb.isShiftPressed,
      HoverLookupModifier.ctrl => kb.isControlPressed,
      HoverLookupModifier.alt => kb.isAltPressed,
    };
  }

  /// [key] 是否就是本查词修饰键本身（左 / 右键均算）。
  bool matchesLogicalKey(LogicalKeyboardKey key) => switch (this) {
    HoverLookupModifier.shift =>
      key == LogicalKeyboardKey.shiftLeft ||
          key == LogicalKeyboardKey.shiftRight,
    HoverLookupModifier.ctrl =>
      key == LogicalKeyboardKey.controlLeft ||
          key == LogicalKeyboardKey.controlRight,
    HoverLookupModifier.alt =>
      key == LogicalKeyboardKey.altLeft || key == LogicalKeyboardKey.altRight,
  };

  /// 本次按键是否是「纯粹按下本查词修饰键」的首次按下沿：
  /// - 仅认 [KeyDownEvent]（自动排除长按产生的 [KeyRepeatEvent] 与 [KeyUpEvent]）；
  /// - 排除其它修饰键同时按下的组合键（如 Ctrl+Shift+P 里顺手按到 Shift 不算查词）。
  bool isPurePressEvent(KeyEvent event, [HardwareKeyboard? keyboard]) {
    if (event is! KeyDownEvent) return false;
    if (!matchesLogicalKey(event.logicalKey)) return false;
    final HardwareKeyboard kb = keyboard ?? HardwareKeyboard.instance;
    if (this != HoverLookupModifier.shift && kb.isShiftPressed) return false;
    if (this != HoverLookupModifier.ctrl && kb.isControlPressed) return false;
    if (this != HoverLookupModifier.alt && kb.isAltPressed) return false;
    if (kb.isMetaPressed) return false;
    return true;
  }

  static HoverLookupModifier fromStorage(Object? raw) {
    for (final HoverLookupModifier m in values) {
      if (m.storageKey == raw) return m;
    }
    return HoverLookupModifier.shift;
  }
}

const String kHoverLookupModifierPrefKey = 'hover_lookup_modifier';

/// 下发给 WebView 页面的一行 JS：设好 `window.__fushiHoverKey`（页面脚本按它门控）。
String hoverLookupModifierJs(HoverLookupModifier modifier) =>
    "window.__fushiHoverKey='${modifier.jsEventFlag}';"
    "window.__fushiHoverKeyName='${modifier.jsKeyName}';";
