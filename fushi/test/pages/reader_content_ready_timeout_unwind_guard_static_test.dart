import 'dart:io';

import 'package:test/test.dart';

/// BUG-868 源码守卫：打开 EPUB 偶发「看似打开、翻页永久失效、进度不保存」。
///
/// 根因 = 内容就绪兜底看门狗的超时回调只摘遮罩，却漏了复位导航态（恢复在飞 / 文档
/// 装载在飞 / 等待句柄）。当 `window.fushiReader` 偶发不回 `onRestoreComplete` 时，
/// 这些恒悬空 → `_paginationInFlight` 恒真 → 翻页 tick 全被守卫吞掉、位置保存也停摆。
///
/// 现在恢复、遮罩、文档装载三样在飞态都归阅读位置机：看门狗到点
/// （`RestoreWatchdogExpired`）在位置机里一次解开三样（行为测：fushi_engine
/// `test/epub/reading_position_machine_test.dart`「看门狗到点前不动，到点按失败收尾并
/// 撤遮罩」），并发出 `RestoreFailed`。本守卫钉页面侧：
/// ① 计时器到点只叫醒位置机，不自己改任何状态；
/// ② `RestoreFailed` 一律经 `_onRestoreFailed` → `_unwindNavigation`，后者放行并清空
///    等待句柄（`_restoreCompleter`），否则 `_navigateToChapterAndWait` 永远挂着；
/// ③ 翻页闸只读位置机的三样在飞态，不另存镜像旗。
void main() {
  String read(String rel) {
    final File f = File(rel);
    expect(f.existsSync(), isTrue, reason: '文件不存在：$rel');
    return f.readAsStringSync().replaceAll('\r\n', '\n');
  }

  String body(String src, String signature) {
    final int start = src.indexOf(signature);
    expect(start, greaterThan(-1), reason: '找不到 $signature');
    final int end = src.indexOf('\n  }\n', start);
    return src.substring(start, end);
  }

  late final String nav;
  setUpAll(() {
    nav = read(
      'lib/src/pages/implementations/reader_fushi/navigation.part.dart',
    );
  });

  test('看门狗计时器到点只叫醒位置机', () {
    final String armed = body(
      nav,
      'void _armRestoreWatchdog(DateTime deadline) {',
    );
    expect(
      armed.contains(
        '_dispatchPosition(RestoreWatchdogExpired(now: DateTime.now()));',
      ),
      isTrue,
      reason: '到点必须交给位置机判（恢复已落定 / 被新一代顶掉时它什么都不做）',
    );
    expect(armed.contains('_readerContentReady'), isFalse);
    expect(armed.contains('_restoreCompleter'), isFalse);
  });

  test('恢复失败一律经 _unwindNavigation 放行并清空等待句柄', () {
    expect(
      nav.contains(
        'case RestoreFailed():\n          _onRestoreFailed(effect);',
      ),
      isTrue,
    );
    final String failed = body(
      nav,
      'void _onRestoreFailed(RestoreFailed failure) {',
    );
    expect(failed.contains('_unwindNavigation();'), isTrue);
    final String unwind = body(nav, 'void _unwindNavigation() {');
    expect(
      unwind.contains('completer.complete(false);'),
      isTrue,
      reason: '必须完成挂起的 restore completer，放行等待方',
    );
    expect(
      unwind.contains('_restoreCompleter = null;'),
      isTrue,
      reason: '必须清空 _restoreCompleter',
    );
  });

  test('翻页闸只读位置机的在飞态', () {
    final String chrome = read(
      'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
    );
    expect(
      chrome.contains(
        'bool get _paginationInFlight =>\n'
        '      _restoreInFlight ||\n'
        '      !_readerContentReady ||\n'
        '      _position.state.awaitingDocument;',
      ),
      isTrue,
    );
  });
}
