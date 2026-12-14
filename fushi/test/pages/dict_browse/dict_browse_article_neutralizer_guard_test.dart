// 词典翻阅阅读区的 WebView 必须整块在 FushiAppUiScaleNeutralizer 下渲染（净缩放 = 1）：
// 否则全局「界面大小」的 FittedBox 把它拉糊，DictionaryPopupWebView 的断言在 debug 下把
// 整块阅读区画成红屏（Windows itest 用真 MDX 跑出来的，BUG-054 同一做法）。
//
// 层次理由：真宿主（词典页里的 `_DictBrowseArticleSurface.build`，依赖反转后由词典页一侧
// 造 WebView）造的是真 WebView，flutter_test 里挂不起来；单测用的是假宿主。这里守住真
// 宿主的构造。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('阅读区正文表面把 DictionaryPopupWebView 包在中和器里', () {
    final String src = File(
      'lib/src/pages/implementations/home_dictionary_page.dart',
    ).readAsStringSync();
    final int surface = src.indexOf(
      'class _DictBrowseArticleSurface implements DictBrowseArticleSurface',
    );
    expect(surface, greaterThanOrEqualTo(0));
    final int start = src.indexOf('Widget build({', surface);
    expect(start, greaterThan(surface));
    final String body = src.substring(start);
    final int neutralizer = body.indexOf('return FushiAppUiScaleNeutralizer(');
    final int webView = body.indexOf('DictionaryPopupWebView(');
    expect(neutralizer, greaterThanOrEqualTo(0));
    expect(webView, greaterThan(neutralizer));
  });
}
