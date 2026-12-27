import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/video_asbplayer_config.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// 设计图 4-a：横向三等分，左亮度、中间字幕浏览器、右音量；关掉时恢复左右各半。
void main() {
  MaterialVerticalSwipeZone zone(double dx, {required bool center}) =>
      resolveMaterialVerticalSwipeZone(
        dx: dx,
        width: 900,
        centerEnabled: center,
      );

  test('开着三等分', () {
    expect(zone(299, center: true), MaterialVerticalSwipeZone.brightness);
    expect(zone(450, center: true), MaterialVerticalSwipeZone.center);
    expect(zone(601, center: true), MaterialVerticalSwipeZone.volume);
  });

  test('关着左右各半', () {
    expect(zone(449, center: false), MaterialVerticalSwipeZone.brightness);
    expect(zone(451, center: false), MaterialVerticalSwipeZone.volume);
  });

  test('设置默认开、关得掉、存得住', () {
    expect(VideoAsbplayerConfig.defaults.subtitleBrowserSwipeGesture, isTrue);
    final VideoAsbplayerConfig off = VideoAsbplayerConfig.defaults.copyWith(
      subtitleBrowserSwipeGesture: false,
    );
    expect(
      VideoAsbplayerConfig.decode(
        jsonEncode(off.toJson()),
      ).subtitleBrowserSwipeGesture,
      isFalse,
    );
  });

  test('fork：手势区在按下时定死，滑动途中不再按当前位置重判', () {
    final String fork = File(
      '../third_party/media_kit_video/lib/media_kit_video_controls/src/'
      'controls/material.dart',
    ).readAsStringSync();
    expect(fork, contains('onVerticalDragDown: _handleVerticalDragDown'));
    expect(fork, isNot(contains('position.dx <=')));
    final String theme = File(
      'lib/src/pages/implementations/video_fushi/controls_theme.part.dart',
    ).readAsStringSync();
    expect(theme, contains('centerVerticalSwipe: _subtitleBrowserSwipe'));
  });

  test('页面：进入时按住播放、收起时放开，续播由 PlaybackHoldSet 决定', () {
    final String part = File(
      'lib/src/pages/implementations/video_fushi/subtitle_browser.part.dart',
    ).readAsStringSync();
    expect(
      part,
      contains('acquire(PlaybackHoldReason.subtitleBrowser, pause: true)'),
    );
    expect(part, contains('release(PlaybackHoldReason.subtitleBrowser)'));
  });
}
