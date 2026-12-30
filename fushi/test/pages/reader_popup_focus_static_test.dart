import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';
import 'reader_fushi_page_source_corpus.dart';

/// 查词弹窗焦点系统守卫。
///
/// 阅读器整页含真实 InAppWebView，普通 widget 测试无法稳定挂载完整弹窗栈；
/// 这里锁住最强可落地的源码契约：
/// - 弹窗词头行的焦点归本页按层持有，键盘与手柄都转给 popup.js；
/// - reader/popup 的 WebView 字级 caret 属于焦点导航，必须跟随全局焦点导航开关。
void main() {
  final String source = readReaderPageSource();
  final String code = _collapse(maskCommentsAndScriptLines(source));

  // 弹窗的词头行在网页里：手柄 / 方向键的焦点由本页转给 popup.js（行为见
  // test/dictionary/popup_entry_head_test.dart 的 headNav 场景）。键盘与手柄两条通道、
  // 焦点归属按层、以及弹窗关掉 / 换内容时放手，缺一条都会留下一个没有主人的焦点环。
  test('header row focus is routed for keyboard and gamepad and released', () {
    expect(
      'if (_popupHeadActive) {'.allMatches(code).length,
      2,
      reason: '键盘与手柄各一处',
    );
    expect(
      code,
      contains('identical(_popupHeadOwner, _caretTopPopupState)'),
      reason: '每一层弹窗都有自己的词头行，焦点归属必须按层认',
    );
    expect(code, contains("await popup.headNav('enter') != 'head'"));
    expect(code, contains('await popup.caretEnter();'));
    for (final String hook in <String>[
      'void onDictionaryStackChanged() {',
      'void onDictionaryPopupRendered(int index) {',
      'void onAllPopupsDismissed() {',
    ]) {
      final int at = code.indexOf(hook);
      expect(at, isNonNegative, reason: hook);
      expect(
        code.substring(at, at + 200),
        contains('_releasePopupHead();'),
        reason: '$hook 必须放掉词头行焦点（热槽 WebView 会被下一次查词复用）',
      );
    }
  });

  test('reader and popup caret focus navigation is gated by the global switch', () {
    expect(
      code,
      contains(
        'bool get _focusNavEnabled => appModel.prefsRepo.experimentalFocusNavigationEnabled;',
      ),
      reason: 'reader/popup WebView 字级 caret 是焦点导航，必须读取全局总开关。',
    );
    expect(
      code,
      contains('_focusNavEnabled ? _handleGamepadAKeyEvent(event) : null'),
      reason: '手柄 A 的进/操作 caret 路径必须跟随总开关。',
    );
    expect(
      'if (_focusNavEnabled && _caretActive)'.allMatches(code).length,
      greaterThanOrEqualTo(2),
      reason: '键盘与手柄的 caret 激活分支都必须用总开关短路。',
    );
    // 2026-11-22 手柄查词统一：手柄不再进 caret（isEnterTriggerGamepad 已删），
    // 只剩键盘 Enter 一处进 caret 判定。
    expect(
      'focusNavEnabled: _focusNavEnabled'.allMatches(code).length,
      greaterThanOrEqualTo(1),
      reason: '键盘 Enter 的进 caret 判定必须透传总开关。',
    );
    // TODO-700 T8：底栏被 ExcludeFocus 排出焦点遍历池后，「↓ 跳底栏」的焦点搬运整段
    // 删除（底栏不再是焦点目标），原 BUG-161「↓ 跳底栏要门控在开关上」诉求随之消失。
    // 两条断言改为断言搬运分支已删，防回退（与 reader_focus_nav_switch_static_test 一致）。
    expect(
      code.contains(
        'if (_focusNavEnabled && !_caretActive && event.logicalKey == LogicalKeyboardKey.arrowDown',
      ),
      isFalse,
      reason: 'TODO-700 T8：键盘 ↓ 把焦点塞进底栏的分支必须删除（底栏退出焦点遍历）。',
    );
    expect(
      code.contains(
        'if (_focusNavEnabled && button == GamepadButton.dpadDown && _showChrome)',
      ),
      isFalse,
      reason: 'TODO-700 T8：手柄 ↓ 把焦点塞进底栏的分支必须删除（底栏退出焦点遍历）。',
    );
  });
}

/// 折叠连续空白，便于匹配被 dart format 折行的多行表达式。
///
/// 注释剥离改用共享的 [maskCommentsAndScriptLines]：本语料含 `webview.part.dart`
/// 三引号串里的大段 JS，需要 Dart 词法掩码（吃掉 `/* */` 块注释与行尾注释——原来的
/// 本地 `_stripDartLineComments` 只丢整行 `//`，把 `_focusNavEnabled` 那些接线整段
/// 包进 `/* */` 就能骗绿）叠加「整行 `//`」规则（吃掉串内 JS 注释）。掩码等长，
/// 折叠后注释只塌成一个空格，跨行匹配行为不变。
String _collapse(String source) =>
    source.replaceAll(RegExp(r'\s+'), ' ').trim();
