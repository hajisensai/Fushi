import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

/// BUG-6471：控制栏「占位」时点正文空白没有反应，只有屏底那一条能收。
///
/// 收放入口各写一份「悬浮走这边、占位走那边」，正文那份多带了一个开关条件，占位形态下
/// 就断了。现在所有入口共用 `_toggleControlBar`，本文件不许再分叉出第二份。
void main() {
  final String src = maskComments(readReaderPageSource());

  String body(String signature) {
    final int start = src.indexOf(signature);
    expect(start, greaterThanOrEqualTo(0), reason: '找不到 $signature');
    return src.substring(start, src.indexOf('\n  }\n', start));
  }

  test('点正文空白收放控制栏，不看「悬浮控制栏」开关', () {
    final String blank = body('void _handleReaderBlankTap(');
    expect(blank, contains('_toggleControlBar();'));
    expect(blank, isNot(contains('tapEmptyToHideChrome')));
    expect(blank, isNot(contains('_bottomBarFloating')));
  });

  test('悬浮与占位都在唯一入口里处理', () {
    final String toggle = body('void _toggleControlBar() {');
    expect(toggle, contains('_handleFloatingChromeReveal()'));
    expect(toggle, contains('_toggleChrome();'));
    expect(
      '_handleFloatingChromeReveal()'.allMatches(src).length,
      2,
      reason: '只该有定义与 _toggleControlBar 里那一次调用；别处要收放栏请调后者',
    );
  });

  test('只有「占位栏已收起时点哪都唤出」与 VN 推进直接展开占位栏', () {
    // 定义 1 + _toggleControlBar 1 + _onBodyTap 1 + VN expandChrome 1。
    expect(
      RegExp(r'\b_toggleChrome\b').allMatches(src).length,
      4,
      reason: '新的收放入口请调 _toggleControlBar：直接翻占位旗，悬浮形态下什么也不会发生',
    );
    expect(body('void _onBodyTap('), contains('_toggleChrome();'));
    expect(
      body('void _handleVnBlankTap()'),
      contains('expandChrome: _toggleChrome'),
    );
  });
}
