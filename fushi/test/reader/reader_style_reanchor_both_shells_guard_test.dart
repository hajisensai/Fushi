import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_pagination_scripts.dart';

/// 样式变更实时下发（`_applyStylesLive` → `beginStyleReanchorInvocation`）的调用串契约。
///
/// 「三种 mode 都实现 beginStyleReanchor / commitStyleReanchor」（BUG-849 分页缺席、
/// BUG-2261 VN 缺席）以前由本文件的「方法 × shell 总表」对 Dart 字符串做 contains 守；
/// 现在那张表就是引擎 core 的宿主契约（`assets/reader_engine/core.js` 的单张
/// `R.INTERFACE`），boot 前逐项核对、缺方法直接失败，并由
/// `test/js/reader_engine_modes.test.mjs` 在 jsdom 里对三种 mode 各执行一次。这里只留
/// 调用串自身的契约。
void main() {
  test('BUG-2261：没有正文引擎的文档上，invocation 自己换 CSS 再返 -1', () {
    final String invocation =
        ReaderPaginationScripts.beginStyleReanchorInvocation('"body{}"');
    // 有引擎 → 交给 mode 原子「换 CSS + 采锚」；没引擎 → 调用点就地换 CSS 再返 -1。
    final int callIdx = invocation.indexOf(
      'window.fushiReader.beginStyleReanchor(el, css)',
    );
    final int swapIdx = invocation.indexOf('el.textContent = css');
    final int minusOneIdx = invocation.lastIndexOf('return -1');
    expect(callIdx, isNonNegative);
    expect(swapIdx, greaterThan(callIdx));
    expect(minusOneIdx, greaterThan(swapIdx), reason: 'CSS 永不丢');
    // 没有正文引擎就没有分页度量可失效（度量挂在 fushiReader 上）。
    expect(invocation, isNot(contains('paginationMetrics')));
    expect(
      invocation,
      isNot(contains('typeof window.fushiReader.beginStyleReanchor')),
      reason: '方法是宿主契约，不再逐方法 typeof 兜底',
    );
  });
}
