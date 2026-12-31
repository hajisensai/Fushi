import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// 源码扫描守卫（BUG-912 #2 / #3 / BUG-914）。
///
/// 三条独立回归防护，都用源码文本断言（涉及私有 State / 静态字段，
/// 无法用 widget 测试直接触达）：
///
/// 1. BUG-912 #2：`dictionary_popup_webview.dart` 不得再有进程级
///    `_inlineAssetsLoadFailed` 永久失败闩。Windows/iOS 内联资产路径下，
///    一次瞬时读盘异常（文件锁 / 磁盘抖动）不该把整进程永久降级到不可靠
///    的 file:// 路径；成功后 `_inlineCss != null` 已能防重复读盘。
/// 2. BUG-914：同文件不得再有 `[dict-perf]` 热路径打点探针。
/// 3. BUG-912 #3：有声书音画同步步进器的连发键（原 `reader_quick_settings_sheet.dart`
///    的 `_RepeatIconButton`，2026-11 抽成 `audiobook_av_sync_stepper.dart` 的
///    `AudiobookRepeatIconButton`，快捷设置与歌词模式同步面板共用）长按手势必须挂
///    `onLongPressCancel`，否则手势被取消（指针滑出 / 识别器被夺走）时 `_timer`
///    会持续连触直到 dispose。
void main() {
  String read(String path) => File(path).readAsStringSync();

  const String popupWebviewPath =
      'lib/src/pages/implementations/dictionary_popup_webview.dart';
  const String repeatButtonPath =
      'lib/src/media/audiobook/audiobook_av_sync_stepper.dart';

  test('BUG-912 #2：弹窗内联资产不再有进程级永久失败闩', () {
    final String src = read(popupWebviewPath);
    expect(
      src.contains('_inlineAssetsLoadFailed'),
      isFalse,
      reason:
          '$popupWebviewPath 不应再有 _inlineAssetsLoadFailed 永久闩'
          '（一次瞬时读盘异常会把内联资产永久降级到 file://，无复位路径）',
    );
    // 门控只判 _inlineCss 非空即可防重复读盘；断言不含永久失败闩条件。
    final DartSource webview = DartSource.file(popupWebviewPath);
    final List<IfStatement> gates =
        nodesOf<IfStatement>(
          webview.body('_ensureInlinePopupAssetsLoaded'),
        ).where((IfStatement stmt) {
          final Statement thenStmt = stmt.thenStatement;
          final bool returns =
              thenStmt is ReturnStatement ||
              (thenStmt is Block &&
                  thenStmt.statements.length == 1 &&
                  thenStmt.statements.single is ReturnStatement);
          return returns &&
              stmt.expression.toSource().startsWith('_inlineCss != null');
        }).toList();
    expect(
      gates,
      isNotEmpty,
      reason: '应保留 `if (_inlineCss != null) return;` 防重复读盘守卫',
    );
    for (final IfStatement gate in gates) {
      final String cond = gate.expression.toSource();
      expect(
        cond.contains('Failed') || cond.contains('||'),
        isFalse,
        reason: '内联资产门控不应再叠加永久失败闩条件（BUG-912 #2）：$cond',
      );
    }
  });

  test('BUG-914：弹窗注入热路径不再有 [dict-perf] 计时探针', () {
    final String src = read(popupWebviewPath);
    expect(
      src.contains('[dict-perf]'),
      isFalse,
      reason: '$popupWebviewPath 不应再有 [dict-perf] 打点（热路径噪声，BUG-914）',
    );
    expect(
      src.contains('swInject'),
      isFalse,
      reason: '$popupWebviewPath 不应再有 swInject 计时 Stopwatch（死变量，BUG-914）',
    );
  });

  test('BUG-912 #3：AudiobookRepeatIconButton 长按手势挂 onLongPressCancel', () {
    final DartSource stepper = DartSource.file(repeatButtonPath);
    final String body = stepper.code(
      callsNamed(
        stepper.body('build', owner: '_AudiobookRepeatIconButtonState'),
        'GestureDetector',
      ).single,
    );
    expect(
      body.contains('onLongPressCancel'),
      isTrue,
      reason:
          'AudiobookRepeatIconButton 的 GestureDetector 必须挂 onLongPressCancel，'
          '否则手势被取消时 _timer 持续连触（BUG-912 #3）',
    );
  });
}
