// tests-for-changes: fushi/apple/HomeWidgets/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Apple 桌面小组件的配色约定（首页重设计稿）：只有「今日复习」（主题色）和「继续」（封面
/// 取色）自带卡面底色，其余共用系统背景；颜色只从 `FushiPalette` 取，染色 / 锁屏模式下由
/// `FushiTone` 统一换成按不透明度分层的白。Swift 在 Windows / Linux CI 上编不了，靠读源码守住。
void main() {
  const String dir = 'apple/HomeWidgets/Extension';
  final String views = File(
    '$dir/FushiHomeWidgetViews.swift',
  ).readAsStringSync();
  final String shared = File(
    '$dir/FushiWidgetTimeline.swift',
  ).readAsStringSync();

  test('only reviews and Continue paint their own card surface', () {
    final Set<String> tinted = RegExp(
      r'struct (\w+): FushiTintedWidget \{',
    ).allMatches('$views\n$shared').map((RegExpMatch m) => m.group(1)!).toSet();
    expect(tinted, <String>{'FushiSrsView', 'FushiContinueView'});
  });

  test('widget views take colours from the palette, not literals', () {
    expect(views, isNot(matches(RegExp(r'Color\(\s*(red|\.sRGB|hue)'))));
    expect(views, isNot(matches(RegExp(r'0x[0-9a-fA-F]{6}'))));
  });

  test('palette tones handle the tinted / vibrant rendering modes', () {
    expect(shared, contains('environment.widgetRenderingMode == .fullColor'));
  });
}
