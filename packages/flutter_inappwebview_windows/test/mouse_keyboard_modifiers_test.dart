import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview_windows/src/in_app_webview/custom_platform_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// #6277：合成模式下 DOM 的 `ctrlKey` / `shiftKey` 取自鼠标事件自带的虚拟键位，键盘留在
/// Flutter 时浏览器进程的键状态表不知道用户按着 Ctrl。每个转发的鼠标事件都必须带上当前
/// 修饰键，页面脚本的 Ctrl+滚轮缩放、Shift 悬停查词才成立。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const int textureId = 6416;
  const MethodChannel manager = MethodChannel(
    'com.pichillilorenzo/flutter_inappwebview_manager',
  );
  const MethodChannel view = MethodChannel(
    'com.pichillilorenzo/custom_platform_view_$textureId',
  );
  const int shift = 0x4; // COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_SHIFT
  const int control = 0x8; // COREWEBVIEW2_MOUSE_EVENT_VIRTUAL_KEYS_CONTROL
  const Offset at = Offset(150, 150);

  final List<MethodCall> calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      manager,
      (MethodCall call) async =>
          call.method == 'createInAppWebView' ? textureId : null,
    );
    messenger.setMockMethodCallHandler(view, (MethodCall call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(manager, null);
    messenger.setMockMethodCallHandler(view, null);
  });

  Future<void> pumpView(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: SizedBox(width: 300, height: 300, child: CustomPlatformView()),
      ),
    );
    await tester.pump();
    await tester.pump();
    calls.clear();
  }

  List<Object?> only(String method) => <Object?>[
    for (final MethodCall c in calls)
      if (c.method == method) c.arguments,
  ];

  Future<void> wheel(WidgetTester tester) => tester.sendEventToBinding(
    const PointerScrollEvent(position: at, scrollDelta: Offset(0, 50)),
  );

  testWidgets('滚轮带上当下按着的 Ctrl / Shift，松开后归零', (WidgetTester tester) async {
    await pumpView(tester);
    await wheel(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await wheel(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftRight);
    await wheel(tester);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await wheel(tester);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftRight);
    await wheel(tester);

    expect(only('setScrollDelta'), <Object?>[
      <Object?>[0.0, -50.0, 0],
      <Object?>[0.0, -50.0, control],
      <Object?>[0.0, -50.0, control | shift],
      <Object?>[0.0, -50.0, shift],
      <Object?>[0.0, -50.0, 0],
    ]);
  });

  testWidgets('悬停、按下、抬起同样带修饰键', (WidgetTester tester) async {
    await pumpView(tester);
    final TestPointer mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendEventToBinding(mouse.hover(at));
    await tester.sendEventToBinding(mouse.down(at));
    await tester.sendEventToBinding(mouse.up());
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);

    final List<Object?> moves = only('setCursorPos');
    expect(moves, isNotEmpty);
    expect(
      moves.map((Object? a) => (a! as List<Object?>)[2]),
      everyElement(shift),
    );
    expect(
      only(
        'setPointerButton',
      ).map((Object? a) => (a! as Map<Object?, Object?>)['modifiers']),
      <int>[shift, shift],
    );
  });

  testWidgets('触控板两指平移不带 Ctrl：碎增量不得让页面按事件数逐档缩放', (WidgetTester tester) async {
    await pumpView(tester);
    final TestPointer pad = TestPointer(2, PointerDeviceKind.trackpad);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendEventToBinding(pad.panZoomStart(at));
    await tester.sendEventToBinding(
      pad.panZoomUpdate(at, pan: const Offset(0, -5)),
    );
    await tester.sendEventToBinding(pad.panZoomEnd());
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(only('setScrollDelta'), <Object?>[
      <Object?>[0.0, -5.0, 0],
    ]);
  });
}
