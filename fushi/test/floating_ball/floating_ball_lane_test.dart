import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/floating_ball/floating_ball_lane.dart';
import 'package:fushi/src/pages/implementations/video_loading_overlay.dart';
import 'package:material_ui/material_ui.dart';

/// 反馈 MYzHRNXJXN：居中的正文页（失败 / 缺失 / 加载中）被全局悬浮球盖住。
void main() {
  testWidgets('FloatingBallLane：长文案在两侧球车道之内折行，不进球的占位', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(874, 402);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const String reason =
        'The video source extension for this episode is not installed or is '
        'disabled. Reinstall or enable it in Browse > Extensions.';
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: FloatingBallLane(child: Center(child: Text(reason))),
        ),
      ),
    );
    final Rect r = tester.getRect(find.text(reason));
    expect(r.left, greaterThanOrEqualTo(kFloatingBallLaneWidth));
    expect(r.right, lessThanOrEqualTo(874 - kFloatingBallLaneWidth));
    expect(r.height, greaterThan(30), reason: '文案应折成多行');
  });

  testWidgets('加载态 overlay 也让出球车道', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(874, 402);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoLoadingOverlay(
            title: 'T' * 200,
            phaseText: 'connecting',
            onBack: () {},
          ),
        ),
      ),
    );
    final Rect r = tester.getRect(find.text('T' * 200));
    expect(r.left, greaterThanOrEqualTo(kFloatingBallLaneWidth));
    expect(r.right, lessThanOrEqualTo(874 - kFloatingBallLaneWidth));
  });

  test('视频页的失败 / 缺失正文必须包在 FloatingBallLane 里', () {
    final String src = File(
      'lib/src/pages/implementations/video_fushi_page.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    for (final String fn in <String>[
      'Widget _buildFailedBody(',
      'Widget _buildMissingResourceBody(',
    ]) {
      final int i = src.indexOf(fn);
      expect(i, greaterThan(0), reason: fn);
      final String head = src.substring(i, i + 1800);
      expect(head, contains('return FloatingBallLane('), reason: fn);
    }
  });
}
