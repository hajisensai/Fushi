import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/hover_lookup_modifier.dart';

/// 设置「悬停查词按键」：偏好值 ↔ 枚举，坏值回到 Shift；下发给 WebView 的那行 JS 与
/// 页面脚本读的全局名（`e[window.__fushiHoverKey]`、`KeyboardEvent.key`）一致。
void main() {
  test('偏好值往返，未知 / 缺省回到 Shift', () {
    for (final HoverLookupModifier m in HoverLookupModifier.values) {
      expect(HoverLookupModifier.fromStorage(m.storageKey), m);
    }
    expect(HoverLookupModifier.fromStorage(null), HoverLookupModifier.shift);
    expect(HoverLookupModifier.fromStorage('meta'), HoverLookupModifier.shift);
  });

  test('JS 侧字段名是 MouseEvent 上真有的修饰键布尔', () {
    expect(HoverLookupModifier.shift.jsEventFlag, 'shiftKey');
    expect(HoverLookupModifier.ctrl.jsEventFlag, 'ctrlKey');
    expect(HoverLookupModifier.alt.jsEventFlag, 'altKey');
    expect(HoverLookupModifier.ctrl.jsKeyName, 'Control');
    expect(
      hoverLookupModifierJs(HoverLookupModifier.alt),
      "window.__fushiHoverKey='altKey';window.__fushiHoverKeyName='Alt';",
    );
  });

  test('matchesLogicalKey 与 isPurePressEvent 区分修饰键、repeat 与组合键', () {
    expect(
      HoverLookupModifier.shift.matchesLogicalKey(LogicalKeyboardKey.shiftLeft),
      isTrue,
    );
    expect(
      HoverLookupModifier.shift.matchesLogicalKey(
        LogicalKeyboardKey.shiftRight,
      ),
      isTrue,
    );
    expect(
      HoverLookupModifier.ctrl.matchesLogicalKey(
        LogicalKeyboardKey.controlLeft,
      ),
      isTrue,
    );
    expect(
      HoverLookupModifier.alt.matchesLogicalKey(LogicalKeyboardKey.altRight),
      isTrue,
    );
    expect(
      HoverLookupModifier.alt.matchesLogicalKey(LogicalKeyboardKey.shiftLeft),
      isFalse,
    );

    const KeyDownEvent shiftDown = KeyDownEvent(
      physicalKey: PhysicalKeyboardKey.shiftLeft,
      logicalKey: LogicalKeyboardKey.shiftLeft,
      timeStamp: Duration.zero,
    );
    const KeyRepeatEvent shiftRepeat = KeyRepeatEvent(
      physicalKey: PhysicalKeyboardKey.shiftLeft,
      logicalKey: LogicalKeyboardKey.shiftLeft,
      timeStamp: Duration(milliseconds: 100),
    );
    const KeyUpEvent shiftUp = KeyUpEvent(
      physicalKey: PhysicalKeyboardKey.shiftLeft,
      logicalKey: LogicalKeyboardKey.shiftLeft,
      timeStamp: Duration(milliseconds: 200),
    );
    const KeyDownEvent ctrlDown = KeyDownEvent(
      physicalKey: PhysicalKeyboardKey.controlLeft,
      logicalKey: LogicalKeyboardKey.controlLeft,
      timeStamp: Duration(milliseconds: 10),
    );

    final HardwareKeyboard kb = HardwareKeyboard();
    kb.handleKeyEvent(shiftDown);
    expect(HoverLookupModifier.shift.isPurePressEvent(shiftDown, kb), isTrue);
    expect(
      HoverLookupModifier.shift.isPurePressEvent(shiftRepeat, kb),
      isFalse,
      reason: '长按自动重复不得再次触发查词',
    );
    expect(HoverLookupModifier.shift.isPurePressEvent(shiftUp, kb), isFalse);
    expect(HoverLookupModifier.ctrl.isPurePressEvent(shiftDown, kb), isFalse);

    // 组合键（Ctrl+Shift）：按下 Ctrl 同时 Shift 已按着不算纯查词修饰键按下。
    kb.handleKeyEvent(ctrlDown);
    expect(
      HoverLookupModifier.ctrl.isPurePressEvent(ctrlDown, kb),
      isFalse,
      reason: '同时按着其它修饰键（组合快捷键）不触发悬停查词',
    );
    expect(HoverLookupModifier.shift.isPurePressEvent(shiftDown, kb), isFalse);
  });
}
