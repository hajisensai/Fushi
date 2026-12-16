// 源码守卫：台词窗「续行缩进」（拍板台 OX0GaMWn7M-ask1）的 Dart ↔ native 契约。
//
// 排版本身（续行首字加 leading spacing、断行 / 行首位置 / 首字框）由 native 测试
// windows/runner/tests/lyric_continuation_indent_test.cpp 在真实 DirectWrite 上验；
// Dart 测试跑不了 C++，这里只锁两件跨语言的事：
//   ① native 宿主从 style 参数里读 `continuationIndent`（Dart 通道下发的同名键），
//      少了这一行，设置页怎么调台词窗都不动；
//   ② native 的钳位上限与 Dart 偏好的上下限同值，两边不各说各话。
import 'dart:io';

import 'package:fushi/src/models/preferences_repository.dart';
import 'package:test/test.dart';

void main() {
  final String window = File(
    'windows/runner/floating_lyric_window.cpp',
  ).readAsStringSync();
  final String channelHost = File(
    'windows/runner/flutter_window.cpp',
  ).readAsStringSync();

  test('native 宿主把 continuationIndent 读进台词窗样式', () {
    expect(
      RegExp(
        r'style\.continuation_indent\s*=\s*DoubleFromValue\(\s*args,\s*'
        r'"continuationIndent"',
      ).hasMatch(channelHost),
      isTrue,
    );
  });

  test('native 钳位上限与 Dart 偏好上下限同值', () {
    final RegExpMatch? match = RegExp(
      r'constexpr double kMaxContinuationIndentChars = ([0-9.]+);',
    ).firstMatch(window);
    expect(match, isNotNull, reason: 'floating_lyric_window.cpp 缺钳位常量');
    final double nativeMax = double.parse(match!.group(1)!);
    expect(nativeMax, PreferencesRepository.galHookTextContinuationIndentMax);
    expect(-nativeMax, PreferencesRepository.galHookTextContinuationIndentMin);
  });
}
