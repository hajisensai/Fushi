import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 反馈 XpAJ2EbqvO：macOS 窗口本来就在系统全屏时，退视频页不得把窗口全屏也退掉。
///
/// 病根在 media_kit_video 的 macOS `Utils.exitNativeFullscreen` 无条件
/// `toggleFullScreen`；进入时窗口已是全屏则 enter 是 no-op，退出却把用户自己的全屏
/// 退了。修法：只有「是我们切进全屏」才在退出时切回。行为门在 NSWindow 上，
/// `flutter test` 下不存在，源码守卫是最强可落地层。
void main() {
  test('macOS exitNativeFullscreen only restores fullscreen entered by us', () {
    final String src = File(
      '../third_party/media_kit_video/macos/Classes/plugin/Utils.swift',
    ).readAsStringSync();
    expect(src, contains('enteredFullscreenByUs'));
    final int exit = src.indexOf('func exitNativeFullscreen');
    expect(exit, greaterThan(0));
    expect(
      RegExp(r'if\s+restore\s*&&').hasMatch(src.substring(exit)),
      isTrue,
      reason: '退出必须以「是我们进的全屏」为条件',
    );
    // 换集接管（BUG-2043）：新集页对上一集切进的全屏再 enter 一次，enter 不得把
    // 「是我们进的」清掉，否则退出不再切回、窗口停在全屏。
    final int enter = src.indexOf('func enterNativeFullscreen');
    expect(enter, greaterThan(0));
    expect(
      src.substring(enter, exit).contains('enteredFullscreenByUs = false'),
      isFalse,
      reason: 'enter 不得清除「是我们进的全屏」标记',
    );
  });
}
