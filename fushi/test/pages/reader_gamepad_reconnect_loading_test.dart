import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// BUG-438 / TODO-889：手柄重连后阅读器无限 loading。
///
/// 根因链（investigator 已定位 file:line）：
///   reader_fushi_page.dart didChangeMetrics → 旧实现每帧 postFrame 直连
///   _syncPageSize（未去抖）→ 手柄连/断引发系统 inset 抖动 → 宽变判定触发
///   _navigateToChapter → navigation.part.dart _beginNavigation 置
///   _readerContentReady=false 重挂 loading 遮罩，并调 _startContentReadyTimeout。
///   旧 _startContentReadyTimeout 每次 cancel 旧 8s timer 再起新 8s（相对 deadline），
///   抖动间隔 <8s 时兜底永远被推迟、到不了点 → loading 永挂（断+重连多次抖动 →
///   「重连概率更大」）。
///
/// 修复两处根因：
///   1. didChangeMetrics 改走与布局约束通道同一条 ~50ms 尾沿防抖
///      （ReaderViewportController.armResizeDebounce），抖动不再每帧触发重导航。
///   2. 恢复看门狗用 wall-clock 绝对截止时刻：抖动重复导航保留仍在未来的截止时刻
///      不外推，兜底仍能到点解除 loading。截止时刻现由位置机
///      （`ReadingPositionMachine`）算，行为测在 fushi_engine
///      `test/epub/reading_position_machine_test.dart`「BUG-438」用例。
///
/// 本文件：源码守卫，锁死页面侧的根因不变式（去抖、计时器只按位置机给的截止时刻
/// 起）+ Android 焦点框重应用加固。
void main() {
  group('BUG-438 source guards', () {
    final String readerSrc = File(
      'lib/src/pages/implementations/reader_fushi_page.dart',
    ).readAsStringSync();
    final String navSrc = File(
      'lib/src/pages/implementations/reader_fushi/navigation.part.dart',
    ).readAsStringSync();
    final String mainActivitySrc = File(
      'android/app/src/main/java/app/fushi/reader/MainActivity.java',
    ).readAsStringSync();

    String didChangeMetricsBody() {
      final int start = readerSrc.indexOf('void didChangeMetrics()');
      expect(start, isNonNegative, reason: '找不到 didChangeMetrics');
      final int end = readerSrc.indexOf('void didChangeAppLifecycleState');
      return readerSrc.substring(start, end > start ? end : readerSrc.length);
    }

    test(
      'didChangeMetrics no longer calls _syncPageSize via raw postFrame',
      () {
        final String body = didChangeMetricsBody();
        // 旧的未去抖直连写法（postFrame 内直接 _syncPageSize）不得复活。
        expect(
          body.contains('addPostFrameCallback'),
          isFalse,
          reason: 'didChangeMetrics 不得再用 postFrame 直连 _syncPageSize（未去抖）',
        );
      },
    );

    test(
      'didChangeMetrics routes through the shared ~50ms resize debounce',
      () {
        final String body = didChangeMetricsBody();
        expect(
          body.contains('_viewport.armResizeDebounce()'),
          isTrue,
          reason: 'didChangeMetrics 必须经 _viewport.armResizeDebounce() 去抖',
        );
        final String viewportSrc = File(
          'lib/src/pages/implementations/reader_fushi/controllers/'
          'reader_viewport_controller.dart',
        ).readAsStringSync();
        final int arm = viewportSrc.indexOf('void armResizeDebounce() {');
        expect(arm, isNonNegative);
        expect(
          viewportSrc
              .substring(arm, (arm + 300).clamp(0, viewportSrc.length))
              .contains('milliseconds: 50'),
          isTrue,
          reason: '去抖窗口必须是 ~50ms（与 noteLayoutConstraints 共用）',
        );
      },
    );

    // 看门狗计时器按位置机给的绝对截止时刻起、抖动重导航不外推：计时器在位置驱动器
    // 里，行为测 test/reader/reading_position_driver_test.dart「看门狗按位置机的绝对截止
    // 时刻到点，抖动重导航不外推（BUG-438）」。
    test('page never arms its own fixed restore timer', () {
      expect(
        navSrc.contains('Timer(const Duration(seconds: 8)'),
        isFalse,
        reason: '不得再用固定 8s 相对 timer（抖动会反复推迟兜底 = 无限 loading）',
      );
      expect(
        navSrc.contains('RestoreWatchdogExpired('),
        isFalse,
        reason: '看门狗只由位置驱动器按 WatchdogArmed 效果武装',
      );
    });

    test(
      'MainActivity re-applies focus-highlight suppression on resume/config',
      () {
        // 症状1 加固：disableSystemFocusHighlight 不再只挂 onCreate。
        expect(
          mainActivitySrc.contains('onConfigurationChanged'),
          isTrue,
          reason: 'MainActivity 必须 override onConfigurationChanged 重应用焦点框抑制',
        );
        final int resumeStart = mainActivitySrc.indexOf(
          'protected void onResume()',
        );
        expect(resumeStart, isNonNegative, reason: '找不到 onResume');
        final int resumeEnd = mainActivitySrc.indexOf(
          'private void resumePendingInstall',
        );
        final String resumeBody = mainActivitySrc.substring(
          resumeStart,
          resumeEnd > resumeStart ? resumeEnd : mainActivitySrc.length,
        );
        expect(
          resumeBody.contains('disableSystemFocusHighlight()'),
          isTrue,
          reason: 'onResume 必须重应用 disableSystemFocusHighlight()',
        );
      },
    );
  });
}
