import 'dart:io';
import 'dart:ui' show ErrorCallback, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/startup/top_level_error_hooks.dart';

import '../helpers/source_guard.dart';

/// BUG-5965：入口共用的 [installTopLevelErrorHooks] 不覆盖宿主已装的
/// `FlutterError.onError`。集成测试在 flutter_test 里跑真实入口时宿主是测试 binding，
/// 直接替换会让框架错误判不了红、测试失败时死循环吃满内存。
void main() {
  testWidgets('installed hook presents to the host handler before the entry', (
    WidgetTester tester,
  ) async {
    final FlutterExceptionHandler? hostFlutter = FlutterError.onError;
    final ErrorCallback? hostPlatform = PlatformDispatcher.instance.onError;
    final List<String> order = <String>[];
    try {
      // 这里的宿主就是测试 binding 的处理器，与 itest 启动 main() 时同一情形。
      installTopLevelErrorHooks(
        onFlutterError: (FlutterErrorDetails details) =>
            order.add('entry:${details.exception}'),
        onPlatformError: (Object error, StackTrace stack) => false,
      );
      FlutterError.reportError(
        const FlutterErrorDetails(exception: 'framework error'),
      );
    } finally {
      FlutterError.onError = hostFlutter;
      PlatformDispatcher.instance.onError = hostPlatform;
    }
    expect(tester.takeException(), 'framework error');
    expect(order, <String>['entry:framework error']);
  });

  test(
    'entries leave presenting to the installer (no direct presentError)',
    () {
      for (final String entry in <String>[
        'lib/app_main.dart',
        'lib/popup_main.dart',
        'lib/second_screen_main.dart',
      ]) {
        final String code = maskComments(
          File(entry).readAsStringSync().replaceAll('\r\n', '\n'),
        );
        expect(
          code,
          contains('installTopLevelErrorHooks('),
          reason: '$entry 必须经共用安装器装顶层错误钩子',
        );
        expect(
          code.contains('FlutterError.presentError'),
          isFalse,
          reason: '$entry 不得自己调 FlutterError.presentError：展示由安装器经宿主处理器做一次',
        );
        expect(
          RegExp(r'FlutterError\.onError\s*=').hasMatch(code),
          isFalse,
          reason: '$entry 不得直接覆盖 FlutterError.onError',
        );
      }
    },
  );
}
