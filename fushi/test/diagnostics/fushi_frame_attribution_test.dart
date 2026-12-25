import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/diagnostics/fushi_binding.dart';
import 'package:fushi/src/diagnostics/ui_activity_probe.dart';
import 'package:fushi/src/utils/components/fushi_theme_cross_fade.dart';
import 'package:fushi/src/utils/misc/smooth_wheel_scroll.dart';
import 'package:material_ui/material_ui.dart';

class _AttributedTestBinding extends AutomatedTestWidgetsFlutterBinding
    with FushiFrameAttribution {
  static void ensureInitialized() {
    try {
      WidgetsBinding.instance;
    } on Object {
      _AttributedTestBinding();
    }
  }
}

void main() {
  _AttributedTestBinding.ensureInitialized();

  testWidgets(
    'FushiFrameAttribution 能在非生产 binding 上记录要帧来源且静置页零空闲帧 (BUG-5583)',
    (WidgetTester tester) async {
      UiActivityProbe.install();
      await tester.pumpWidget(
        MaterialApp(
          home: FushiThemeCrossFade(
            enabled: true,
            child: SmoothWheelScrollScope(
              child: Scaffold(
                body: ListView(
                  children: const <Widget>[
                    SizedBox(height: 200, child: Text('idle-shell')),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 静置后不应再有任何挂起的帧调度或瞬时帧回调。
      expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
      expect(SchedulerBinding.instance.transientCallbackCount, 0);

      // 触发一次受控帧请求，验证 FushiFrameAttribution 在测试 binding 下也能归因 req=。
      final String? baseline = UiActivityProbe.probe();
      expect(baseline, isNotNull);
      expect(baseline, contains('frames='));

      SchedulerBinding.instance.scheduleFrame();
      await tester.pump();
      final String? after = UiActivityProbe.probe();
      expect(after, isNotNull);
      expect(after, contains('req='));
      expect(after, isNot(contains('req=0')));
    },
  );
}
