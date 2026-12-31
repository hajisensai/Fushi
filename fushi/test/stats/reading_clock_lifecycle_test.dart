import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/focus/main_window_focus_gate.dart';
import 'package:fushi/src/stats/reading_clock_lifecycle.dart';

void main() {
  final List<bool> stops = <bool>[];
  int saves = 0;
  late VoidCallback dispose;

  void bind(
    WidgetTester tester, {
    bool windows = true,
    bool foreground = true,
  }) {
    debugMainWindowFocusGateAppliesOverride = windows;
    mainWindowForegroundNotifier.value = foreground;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    stops.clear();
    saves = 0;
    dispose = watchReadingClockLifecycle(
      setStopped: stops.add,
      flushPosition: () async {
        saves++;
      },
    );
    addTearDown(() {
      dispose();
      debugMainWindowFocusGateAppliesOverride = null;
      mainWindowForegroundNotifier.value = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
  }

  testWidgets('Windows：正文取焦、查词又归还时不停表、不触发位置探针', (tester) async {
    bind(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(stops, isEmpty);
    expect(saves, 0);
  });

  testWidgets('Windows：WebView2 已持焦时切窗和切回，Flutter 一直 inactive', (tester) async {
    bind(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(stops, isEmpty);
    mainWindowForegroundNotifier.value = false;
    expect(stops, <bool>[true]);
    mainWindowForegroundNotifier.value = true;
    expect(stops, <bool>[true, false]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(stops, <bool>[true, false]);
    expect(saves, 1);
  });

  testWidgets('Windows：主窗先失焦、Flutter 先恢复，不重复停表也不提前续表', (tester) async {
    bind(tester);
    mainWindowForegroundNotifier.value = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(stops, <bool>[true]);
    expect(saves, 1);
    mainWindowForegroundNotifier.value = true;
    expect(stops, <bool>[true, false]);
  });

  testWidgets('Windows：主窗通知未到时最小化也停表，仍隐藏时不能重启', (tester) async {
    bind(tester);
    final change = tester.binding.handleAppLifecycleStateChanged;
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.hidden);
    expect(stops, <bool>[true]);
    mainWindowForegroundNotifier.value = false;
    change(AppLifecycleState.paused);
    mainWindowForegroundNotifier.value = true;
    expect(stops, <bool>[true]);
    change(AppLifecycleState.hidden);
    change(AppLifecycleState.inactive);
    change(AppLifecycleState.resumed);
    expect(stops, <bool>[true, false]);
    expect(saves, 1);
  });

  testWidgets('Windows：后台开书时不启动也不写空位置，关书后解绑两路信号', (tester) async {
    bind(tester, foreground: false);
    expect(stops, <bool>[true]);
    expect(saves, 0);
    mainWindowForegroundNotifier.value = true;
    expect(stops, <bool>[true, false]);
    dispose();
    dispose = () {};
    mainWindowForegroundNotifier.value = false;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(stops, <bool>[true, false]);
    expect(saves, 0);
  });

  testWidgets('其他平台仍按 inactive / paused 停表落位置，仅 resumed 续表', (tester) async {
    bind(tester, windows: false);
    final change = tester.binding.handleAppLifecycleStateChanged;
    mainWindowForegroundNotifier.value = false;
    expect(stops, isEmpty);
    change(AppLifecycleState.inactive);
    expect(stops, <bool>[true]);
    change(AppLifecycleState.hidden);
    change(AppLifecycleState.paused);
    expect(saves, 2);
    change(AppLifecycleState.hidden);
    change(AppLifecycleState.inactive);
    expect(stops, isNot(contains(false)));
    change(AppLifecycleState.resumed);
    expect(stops.last, isFalse);
  });
}
