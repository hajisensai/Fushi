// BUG-6385：Linux WebView 的每个指针事件都要带上此刻的键盘修饰键。
//
// 阅读器 / 漫画的悬停查词看页面 `mousemove` 的 `e.shiftKey`；WebView 没有 Flutter
// 键盘焦点（本仓让键盘留在宿主，见 custom_platform_view.dart 的 `autofocus: false`）
// 时 Shift 键事件到不了原生侧，修饰键只能随指针事件一起送过去。这里在 WebView
// **没有焦点**的前提下按住 Shift，再悬停 / 点击 / 滚轮 / 触摸，逐条核对送往原生的调用。
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview_linux/src/in_app_webview/_static_channel.dart';
import 'package:flutter_inappwebview_linux/src/in_app_webview/custom_platform_view.dart';
import 'package:flutter_test/flutter_test.dart';

const int _kTextureId = 7;
const int _kShift = 2;
const int _kControl = 1;

const MethodChannel _viewChannel = MethodChannel(
  'com.pichillilorenzo/custom_platform_view_$_kTextureId',
);
const EventChannel _viewEvents = EventChannel(
  'com.pichillilorenzo/custom_platform_view_${_kTextureId}_events',
);

class _NoEvents extends MockStreamHandler {
  @override
  void onListen(Object? arguments, MockStreamHandlerEventSink events) {}

  @override
  void onCancel(Object? arguments) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final List<MethodCall> calls = <MethodCall>[];
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(IN_APP_WEBVIEW_STATIC_CHANNEL, (
      MethodCall call,
    ) async {
      return call.method == 'createInAppWebView' ? _kTextureId : null;
    });
    messenger.setMockMethodCallHandler(_viewChannel, (MethodCall call) async {
      calls.add(call);
      return null;
    });
    messenger.setMockStreamHandler(_viewEvents, _NoEvents());
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(IN_APP_WEBVIEW_STATIC_CHANNEL, null);
    messenger.setMockMethodCallHandler(_viewChannel, null);
    messenger.setMockStreamHandler(_viewEvents, null);
  });

  /// 指针调用送出的修饰键：setCursorPos / setScrollDelta 是列表第 3 项，
  /// setPointerButton / sendTouchEvent 是 map 的 `modifiers`。
  int? modifiersOf(MethodCall call) {
    final Object? args = call.arguments;
    if (args is List) return args.length > 2 ? args[2] as int? : null;
    if (args is Map) return args['modifiers'] as int?;
    return null;
  }

  Iterable<MethodCall> pointerCalls(String method) =>
      calls.where((MethodCall c) => c.method == method);

  Future<Offset> pumpView(WidgetTester tester) async {
    // 宿主自己的焦点：键盘留在 Flutter，WebView 不拿焦点（与阅读器一致）。
    final FocusNode host = FocusNode(debugLabel: 'host');
    addTearDown(host.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Focus(
          focusNode: host,
          autofocus: true,
          child: const Center(
            child: SizedBox(
              width: 200,
              height: 120,
              child: CustomPlatformView(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(host.hasFocus, isTrue);
    return tester.getCenter(find.byType(CustomPlatformView));
  }

  testWidgets('Shift held over an unfocused view reaches every pointer event', (
    WidgetTester tester,
  ) async {
    final Offset center = await pumpView(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    // 焦点不在 WebView：Shift 没有作为按键送到原生侧。
    expect(pointerCalls('sendKeyEvent'), isEmpty);

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: center - const Offset(30, 0));
    await mouse.moveTo(center);
    await tester.pump();
    expect(pointerCalls('setCursorPos'), isNotEmpty);
    expect(
      pointerCalls('setCursorPos').map(modifiersOf),
      everyElement(_kShift),
    );

    await tester.sendEventToBinding(
      PointerScrollEvent(
        kind: PointerDeviceKind.mouse,
        position: center,
        scrollDelta: const Offset(0, 40),
      ),
    );
    await tester.pump();
    expect(pointerCalls('setScrollDelta'), hasLength(1));
    expect(modifiersOf(pointerCalls('setScrollDelta').single), _kShift);

    calls.clear();
    await mouse.down(center);
    await tester.pump();
    await mouse.up();
    await tester.pumpAndSettle();
    final List<MethodCall> buttons = pointerCalls('setPointerButton').toList();
    expect(
      buttons.map((MethodCall c) => (c.arguments as Map)['kind']),
      containsAll(<int>[
        InAppWebViewPointerEventKind.down.index,
        InAppWebViewPointerEventKind.up.index,
      ]),
    );
    expect(buttons.map(modifiersOf), everyElement(_kShift));

    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await mouse.removePointer();
  });

  testWidgets('releasing the key clears it from the next hover', (
    WidgetTester tester,
  ) async {
    final Offset center = await pumpView(tester);
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: center);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await mouse.moveBy(const Offset(4, 0));
    await tester.pump();
    expect(modifiersOf(pointerCalls('setCursorPos').last), _kShift);

    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await mouse.moveBy(const Offset(4, 0));
    await tester.pump();
    expect(modifiersOf(pointerCalls('setCursorPos').last), 0);

    await mouse.removePointer();
  });

  testWidgets('touch events carry their own modifiers, not the last hover\'s', (
    WidgetTester tester,
  ) async {
    final Offset center = await pumpView(tester);
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: center);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await mouse.moveBy(const Offset(4, 0));
    await tester.pump();
    expect(modifiersOf(pointerCalls('setCursorPos').last), _kShift);

    // Shift 在鼠标停住之后松开，没有新的鼠标事件把它清掉：触摸不得带着它。
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    calls.clear();
    final TestGesture plain = await tester.startGesture(center);
    await tester.pump();
    await plain.moveBy(const Offset(0, 6));
    await plain.up();
    await tester.pump();
    expect(
      pointerCalls('sendTouchEvent').map((MethodCall c) {
        return (c.arguments as Map)['type'];
      }),
      <int>[0, 2, 1],
    );
    expect(pointerCalls('sendTouchEvent').map(modifiersOf), everyElement(0));

    // 按着 Shift 触摸：按下 / 移动 / 抬起 / 取消都带上。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    calls.clear();
    final TestGesture shifted = await tester.startGesture(center);
    await tester.pump();
    await shifted.moveBy(const Offset(0, 6));
    await shifted.up();
    final TestGesture cancelled = await tester.startGesture(center);
    await tester.pump();
    await cancelled.cancel();
    await tester.pump();
    expect(
      pointerCalls('sendTouchEvent').map((MethodCall c) {
        return (c.arguments as Map)['type'];
      }),
      <int>[0, 2, 1, 0, 3],
    );
    expect(
      pointerCalls('sendTouchEvent').map(modifiersOf),
      everyElement(_kShift),
    );

    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await mouse.removePointer();
  });

  testWidgets(
    'modifier bits follow the WPE layout (Control=1 Shift=2 Alt=4 Meta=8)',
    (WidgetTester tester) async {
      final HardwareKeyboard keyboard = HardwareKeyboard.instance;
      expect(wpeKeyboardModifiersOf(keyboard), 0);
      final List<(LogicalKeyboardKey, int)> keys = <(LogicalKeyboardKey, int)>[
        (LogicalKeyboardKey.controlLeft, _kControl),
        (LogicalKeyboardKey.shiftRight, _kShift),
        (LogicalKeyboardKey.altLeft, 4),
        (LogicalKeyboardKey.metaLeft, 8),
      ];
      int expected = 0;
      for (final (LogicalKeyboardKey key, int bit) in keys) {
        await tester.sendKeyDownEvent(key);
        expected |= bit;
        expect(wpeKeyboardModifiersOf(keyboard), expected);
      }
      // 原生侧 in_app_webview.h 的 kKeyboardModifierMask 只收这 4 位。
      expect(expected, 0xF);
      for (final (LogicalKeyboardKey key, int _) in keys) {
        await tester.sendKeyUpEvent(key);
      }
      expect(wpeKeyboardModifiersOf(keyboard), 0);
    },
  );
}
