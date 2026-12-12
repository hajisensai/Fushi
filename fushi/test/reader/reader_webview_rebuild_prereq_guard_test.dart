import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// TODO-2603（BUG-1386 派生）接线守卫：阅读器要具备 renderer 死后**重建**的能力，
/// 三处前置必须一直接在真实路径上。
///
/// 前置 ①（恢复目标由实时样本接管）已收进位置机（`ReadingPositionMachine` 的
/// `ViewportSampled`），真行为测在 `reading_position_restore_target_test.dart` 与
/// `packages/fushi_engine/test/epub/reading_position_machine_test.dart`，不再读源码。
/// 本守卫只剩两处与位置机无关的前置。窗口一律用 [methodBody] 的花括号配对。
void main() {
  final String navigation = File(
    'lib/src/pages/implementations/reader_fushi/navigation.part.dart',
  ).readAsStringSync();
  final String webview = File(
    'lib/src/pages/implementations/reader_fushi/webview.part.dart',
  ).readAsStringSync();
  final String page = File(
    'lib/src/pages/implementations/reader_fushi_page.dart',
  ).readAsStringSync();

  group('前置 ②：调试钩子断言按所有者身份判，同一 State 重装不炸', () {
    test('onWebViewCreated 用 debugHookOwner 身份判据，不再判「钩子必须为 null」', () {
      final String body = methodBody(
        webview,
        'onWebViewCreated: (controller) {',
      );
      expect(
        containsCodeLine(
          body,
          'identical(ReaderFushiPage.debugHookOwner, this)',
        ),
        isTrue,
        reason: '重装合法性必须按所有者身份判（State 不重建，第二次 onWebViewCreated 合法）',
      );
      expect(
        containsCodeLine(body, 'ReaderFushiPage.debugHookOwner = this;'),
        isTrue,
        reason: '装钩子时必须登记所有者，否则身份判据永远是 null 分支、检测力度归零',
      );
      for (final String stale in <String>[
        'ReaderFushiPage.debugEvaluateJavascript == null,',
        'ReaderFushiPage.debugCaptureWebView == null,',
      ]) {
        expect(
          containsCodeLine(body, stale),
          isFalse,
          reason:
              '旧断言把「同一页重装」误判成「两个阅读器同时活着」，'
              'renderer 死后重建必炸（TODO-2603 前置 ②）：$stale',
        );
      }
    });

    test('dispose 释放钩子所有权', () {
      final String body = methodBody(page, 'void dispose() {');
      expect(
        containsCodeLine(body, 'ReaderFushiPage.debugHookOwner = null;'),
        isTrue,
        reason: '不释放所有权，下一个阅读器装钩子时会被身份判据判成「两个阅读器」',
      );
    });
  });

  group('前置 ③：_refreshProgress 的 evaluateJavascript 有错误边界', () {
    test(
      'try/catch 包住 evaluateJavascript，且 fail-open 补 ErrorLogService.log',
      () {
        // 取样（evaluateJavascript + 错误边界）收在共用取样口
        // `_takeStableProgressSnapshot`；_refreshProgress 经它取样并给出自己的
        // source tag。
        final String refresh = methodBody(
          navigation,
          'Future<void> _refreshProgress() async {',
        );
        expect(
          containsCodeLine(refresh, 'await _takeStableProgressSnapshot('),
          isTrue,
          reason: '_refreshProgress 必须经带错误边界的共用取样口取样',
        );
        expect(
          containsIdentifierCall(refresh, 'evaluateJavascript'),
          isFalse,
          reason: '_refreshProgress 不得绕开取样口裸调 evaluateJavascript',
        );
        final String body = methodBody(
          navigation,
          '_takeStableProgressSnapshot(String errorSource) async {',
        );
        final String code = maskComments(body);

        final int tryIdx = code.indexOf('try {');
        final int evalIdx = code.indexOf(
          'await controller.evaluateJavascript(',
        );
        final int catchIdx = code.indexOf('} catch (e, stack) {');

        expect(
          tryIdx,
          greaterThanOrEqualTo(0),
          reason:
              '报废 controller 上的 evaluateJavascript 会抛（或永不完成），'
              '裸 await 变成未捕获异步错误（TODO-2603 前置 ③）',
        );
        expect(evalIdx, greaterThan(tryIdx));
        expect(catchIdx, greaterThan(evalIdx));
        expect(
          containsCodeLine(refresh, "'ReaderFushi._refreshProgress.eval'"),
          isTrue,
          reason: 'fail-open 不得吞成静默：必须带 source tag 落 ErrorLogService.log',
        );
        expect(
          RegExp(r'ErrorLogService\.instance\s*\.log\(').hasMatch(code),
          isTrue,
          reason: 'catch 里必须真的调 ErrorLogService.instance.log',
        );
      },
    );
  });
}
