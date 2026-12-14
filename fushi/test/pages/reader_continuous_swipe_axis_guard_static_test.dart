import 'package:test/test.dart';

import '../helpers/reader_engine_sources.dart';
import '../helpers/source_guard.dart';

/// BUG-239 源码守卫：阅读器统一手势 `_gestureEnd` 的 onSwipe 回传必须被「这个 mode 的
/// 横滑是否翻页」门控（连续模式视口原生滚动，不发跨轴 onSwipe）。门控由 mode 的策略方法
/// `swipeTurnsPage()` 回答，install.js 不读 viewMode。真跑三种 mode 的断言在
/// `test/js/reader_engine_modes.test.mjs`；这里锁源码不回退。
void main() {
  late String install;

  setUpAll(() {
    install = readerEngineFile('install');
  });

  test(
    'swipeTurnsPage is answered per mode (continuous does not turn pages)',
    () {
      expect(
        readerEngineFile('mode_continuous'),
        contains('swipeTurnsPage: function() { return false; },'),
        reason: '连续模式靠原生滚动翻屏，横滑不得翻页',
      );
      expect(
        readerEngineFile('mode_paginated'),
        contains('swipeTurnsPage: function() { return true; },'),
      );
      expect(
        readerEngineFile('mode_vn'),
        contains('swipeTurnsPage: function() { return true; },'),
      );
    },
  );

  test('onSwipe firing in _gestureEnd is gated by swipeTurnsPage()', () {
    expect(
      install.contains('if (_fushiSwipeTurnsPage() && absDx > absDy'),
      isTrue,
      reason: '连续模式不得在 _gestureEnd 回传 onSwipe（轴向冲突），必须由 swipeTurnsPage 门控',
    );
    expect(maskJsComments(install).contains('C.viewMode'), isFalse);
  });

  test('does not regress to the unconditional horizontal-only onSwipe', () {
    // 旧实现是无条件的 `if (absDx > absDy && (...)`（无门控）。
    expect(
      install.contains('if (absDx > absDy && (absDx >='),
      isFalse,
      reason: '旧的无门控水平滑动 onSwipe 必须移除，否则连续模式回归轴向冲突',
    );
  });
}
