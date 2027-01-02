import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/node_runtime.dart';

/// Issue #6274：小说（分页 paginated、连续滚动 continuous、视觉小说 vn 三种阅读模式）
/// 鼠标停在字上再按查词修饰键（Shift / Ctrl / Alt）就地查词：
/// - 记住最后鼠标位置，按下修饰键就地查一次（DOM keydown 与宿主 `__fushiTriggerHoverLookup`）；
/// - 同一位置重复按 / 连按 / repeat / 8px 内微抖不重复查；
/// - 鼠标离开视口（mouseleave / mouseout / 宿主通知）、窗口失焦（blur）后不误查；
/// - 分页翻页、连续滚动、VN 切屏、关弹窗时鼠标没动：只复位去重锚，原地再按查现在压着的字；
/// - 键盘光标模式（caret）激活时完全不触发，Shift+方向键扩选不受影响；
/// - macOS 宿主腿平台（`__fushiHostHoverLookup = true`）JS 腿让路。
void main() {
  final NodeTestRuntime runtime = NodeTestRuntime.probe();

  test(
    'reader stationary hover lookup works across paginated / continuous / vn modes',
    skip: runtime.skipReason,
    () {
      final String node = runtime.requireNode();
      final ProcessResult result = Process.runSync(
        node,
        <String>['test/reader/reader_stationary_hover_lookup_behavior_test.js'],
        workingDirectory: Directory.current.path,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      expect(
        result.exitCode,
        0,
        reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
      );
      expect(
        result.stdout.toString().trim(),
        contains('OK 11 reader stationary hover scenarios'),
      );
    },
  );
}
