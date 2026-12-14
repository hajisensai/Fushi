import 'dart:ui' show AppLifecycleState;

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/floating_ball/floating_ball_config.dart';

/// 生命周期 → 应用外球让不让位（隐藏）。群反馈：Fushi 在前台时应用内、应用外
/// 两颗球并排出现。
void main() {
  bool yields({
    bool inApp = true,
    AppLifecycleState lifecycle = AppLifecycleState.resumed,
    bool desktop = false,
    bool pip = false,
  }) => floatingBallSystemBallYieldsToInApp(
    inAppBallEnabled: inApp,
    lifecycle: lifecycle,
    desktop: desktop,
    inPictureInPicture: pip,
  );

  group('桌面：只认 resumed', () {
    test('resumed 让位，其余（失焦 inactive / 最小化 hidden / paused）露面', () {
      for (final AppLifecycleState state in AppLifecycleState.values) {
        expect(
          yields(desktop: true, lifecycle: state),
          state == AppLifecycleState.resumed,
          reason: '$state',
        );
      }
    });
  });

  group('Android：可见即让位', () {
    test('窗口回到前台、焦点仍在 WebView 时不依赖后续 resumed', () {
      final List<bool> visibility = <AppLifecycleState>[
        AppLifecycleState.resumed,
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
      ].map((AppLifecycleState state) => yields(lifecycle: state)).toList();
      expect(visibility, <bool>[true, true, false, false, false, true]);
    });

    test('宿主重建时直接读当前状态，未关联可见窗口时不让位', () {
      expect(yields(lifecycle: AppLifecycleState.inactive), isTrue);
      expect(yields(lifecycle: AppLifecycleState.detached), isFalse);
    });

    test('画中画：Fushi 只剩小窗，露面', () {
      expect(yields(pip: true), isFalse);
      expect(yields(pip: true, lifecycle: AppLifecycleState.inactive), isFalse);
    });
  });

  test('应用内球关着：任何平台、任何状态都不让位', () {
    for (final bool desktop in <bool>[false, true]) {
      for (final AppLifecycleState state in AppLifecycleState.values) {
        expect(
          yields(inApp: false, desktop: desktop, lifecycle: state),
          isFalse,
          reason: 'desktop=$desktop $state',
        );
      }
    }
  });
}
