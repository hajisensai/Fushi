// spec 2026-07-10 — OverlayWindowChannel 抽取的契约测试：
// ① 两条 channel（global_lookup / 任意第二实例）互不串线；
// ② GlobalLookupChannel 静态门面仍走 global_lookup channel 名（1700 行
//    controller 零改动的前提）；
// ③ resolveBridge 双重 jsonEncode 契约保持（adapter 侧 JSON.parse(arg)）。

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/global_lookup_channel.dart';
import 'package:fushi/src/lookup/overlay_window_channel.dart';
import 'package:fushi_platform/fushi_channels.dart';

/// 第二实例的通道名（任意，只要与 global_lookup 不同）。
const MethodChannel kSecondChannel = MethodChannel(
  'app.fushi.reader/test_second_overlay',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final List<String> globalCalls = <String>[];
  final List<String> panelCalls = <String>[];
  MethodCall? lastGlobalCall;
  MethodCall? lastPanelCall;

  setUp(() {
    globalCalls.clear();
    panelCalls.clear();
    lastGlobalCall = null;
    lastPanelCall = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(FushiChannels.globalLookup, (
          MethodCall call,
        ) async {
          globalCalls.add(call.method);
          lastGlobalCall = call;
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(kSecondChannel, (MethodCall call) async {
          panelCalls.add(call.method);
          lastPanelCall = call;
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(FushiChannels.globalLookup, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(kSecondChannel, null);
  });

  test('GlobalLookupChannel 静态门面仍走 global_lookup channel', () async {
    await GlobalLookupChannel.hide(notify: false);
    await GlobalLookupChannel.render('{}');
    expect(globalCalls, <String>['hide', 'render']);
    expect(panelCalls, isEmpty);
  });

  test(
    'gal layout work area carries full viewport and fixed root origin',
    () async {
      await GlobalLookupChannel.showAt(
        x: 0,
        y: 0,
        width: 1600,
        height: 1020,
        capWidth: 3840,
        capHeight: 2160,
        capOriginX: 1120,
        capOriginY: 64,
      );
      final Map<Object?, Object?> args =
          lastGlobalCall!.arguments as Map<Object?, Object?>;
      expect(args['capW'], 3840, reason: 'stack uses the full game viewport');
      expect(args['capH'], 2160);
      expect(args['capX'], 1120, reason: 'root is not assumed to start at 0,0');
      expect(args['capY'], 64);
    },
  );

  test('revealStack forwards the renderer geometry epoch', () async {
    await GlobalLookupChannel.revealStack(
      dx: -40,
      dy: 12,
      width: 960,
      height: 640,
      geometryEpoch: 37,
      left: -20,
      top: 6,
    );
    expect(lastGlobalCall?.method, 'revealStack');
    final Map<Object?, Object?> args =
        lastGlobalCall!.arguments as Map<Object?, Object?>;
    expect(args['dx'], -40);
    expect(args['dy'], 12);
    expect(args['width'], 960);
    expect(args['height'], 640);
    expect(args['geometryEpoch'], 37);
    expect(args['left'], -20);
    expect(args['top'], 6);
  });

  test('capture suppression carries one exact generation and route', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(FushiChannels.globalLookup, (
          MethodCall call,
        ) async {
          globalCalls.add(call.method);
          lastGlobalCall = call;
          return true;
        });
    final bool hidden = await GlobalLookupChannel.suspendForCapture(41);
    expect(hidden, isTrue);
    expect(lastGlobalCall?.method, 'suspendForCapture');
    Map<Object?, Object?> args =
        lastGlobalCall!.arguments as Map<Object?, Object?>;
    expect(args['captureGeneration'], 41);
    expect(args['source'], 'desktop');

    final bool restored = await GlobalLookupChannel.restoreAfterCapture(41);
    expect(restored, isTrue);
    expect(lastGlobalCall?.method, 'restoreAfterCapture');
    args = lastGlobalCall!.arguments as Map<Object?, Object?>;
    expect(args['captureGeneration'], 41);
    expect(args.containsKey('returnForeground'), isFalse);

    // 反馈 6RETmKY1TH：放回卡片时顺带把前台交还给原程序。
    await GlobalLookupChannel.restoreAfterCapture(42, returnForeground: 0x2468);
    args = lastGlobalCall!.arguments as Map<Object?, Object?>;
    expect(args['captureGeneration'], 42);
    expect(args['returnForeground'], 0x2468);
  });

  test('卡内改句子：借 / 还键盘发给当前 route 的窗口', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(FushiChannels.globalLookup, (
          MethodCall call,
        ) async {
          lastGlobalCall = call;
          return (call.arguments as Map<Object?, Object?>)['active'];
        });
    expect(await GlobalLookupChannel.setCardTextInput(true), isTrue);
    expect(lastGlobalCall?.method, 'setCardTextInput');
    expect(await GlobalLookupChannel.setCardTextInput(false), isFalse);
  });

  test('第二实例走自己的 channel，与 global_lookup 互不串线', () async {
    const OverlayWindowChannel panel = OverlayWindowChannel(kSecondChannel);
    await panel.hide();
    await panel.setBlockCapture(true);
    expect(panelCalls, <String>['hide', 'setBlockCapture']);
    expect(globalCalls, isEmpty);
  });

  test('resolveBridge 保持双重 jsonEncode 契约（adapter JSON.parse(arg)）', () async {
    const OverlayWindowChannel panel = OverlayWindowChannel(kSecondChannel);
    await panel.resolveBridge(7, <String, Object?>{'ok': true});
    final Map<Object?, Object?> args =
        lastPanelCall!.arguments as Map<Object?, Object?>;
    // 外层 jsonEncode 产出 JS 字符串字面量：值本身是 '"{\"ok\":true}"'。
    expect(args['id'], 7);
    expect(args['value'], '"{\\"ok\\":true}"');
  });

  test('BUG-2859：route 作废后前向调用照旧丢弃，但 bridge 应答必须送达', () async {
    final OverlayWindowChannel stale = OverlayWindowChannel(
      kSecondChannel,
      target: 'galCard',
      lookupEpoch: 3,
      routeIsValid: () => false,
    );
    // 前向调用：作废 route 排队的 Timer/Future 不得复活旧卡面。
    await stale.hide();
    expect(panelCalls, isEmpty);
    // 应答：页面还在 await 这颗 promise（查重比关卡慢一步就是这个形态），丢掉它
    // popup.js 会让这个词条永远等下去、再也点不出卡。
    await stale.resolveBridge(9, false);
    expect(panelCalls, <String>['resolveBridge']);
    final Map<Object?, Object?> args =
        lastPanelCall!.arguments as Map<Object?, Object?>;
    expect(args['id'], 9);
    expect(args['target'], 'galCard');
  });

  test('showAt 解析 native map 回复（work area + 窗口原点偏移）', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(kSecondChannel, (MethodCall call) async {
          return <String, Object?>{
            'ok': true,
            'workW': 2560,
            'workH': 1400,
            'cursorWorkX': 120,
            'cursorWorkY': 80,
            // BUG-859 — 光标显示器 dpr（native 用 FlutterDesktopGetDpiForMonitor
            // 上报）；Dart 必须用它（而非主窗口 dpr）把上面的物理 px 换算成 CSS px。
            'monitorDpr': 1.25,
          };
        });
    const OverlayWindowChannel panel = OverlayWindowChannel(kSecondChannel);
    final GlobalLookupShowResult r = await panel.showAt(
      x: 100,
      y: 60,
      width: 380,
      height: 520,
    );
    expect(r.ok, isTrue);
    expect(r.workWidth, 2560);
    expect(r.workHeight, 1400);
    expect(r.cursorWorkX, 120);
    expect(r.cursorWorkY, 80);
    expect(r.monitorDpr, 1.25);
  });

  test('showAt 旧 native 回复（无 monitorDpr 键）回退 0', () async {
    // BUG-859 — 旧 native / 查询失败：monitorDpr 缺省 0，controller 据此回退主窗口
    // dpr（行为与修复前逐字节一致，Never break userspace）。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(kSecondChannel, (MethodCall call) async {
          return <String, Object?>{'ok': true, 'workW': 1920, 'workH': 1040};
        });
    const OverlayWindowChannel panel = OverlayWindowChannel(kSecondChannel);
    final GlobalLookupShowResult r = await panel.showAt(
      x: 0,
      y: 0,
      width: 380,
      height: 520,
    );
    expect(r.monitorDpr, 0);
  });

  test('JS 自带的查询路由优先于 native 窗口当前路由', () async {
    const StandardMethodCodec codec = StandardMethodCodec();
    const OverlayWindowChannel panel = OverlayWindowChannel(kSecondChannel);
    OverlayReverseEvent? received;
    panel.setHandlers(
      onGetMedia: (_) async => null,
      onJsMessage: (_) {},
      onRoutedJsMessage: (OverlayReverseEvent event) => received = event,
    );

    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          kSecondChannel.name,
          codec.encodeMethodCall(
            const MethodCall('jsMessage', <String, Object?>{
              'payload':
                  '{"handler":"overlaySize","__source":"desktop",'
                  '"__routeEpoch":2,"__lookupEpoch":3}',
              // ShowAt 已把 native HWND 改绑到新查询，但这条消息是在改绑前
              // 由旧页面排队的；消息内 epoch 才是事件发生时的不可变身份。
              'source': 'desktop',
              'routeEpoch': 9,
              'lookupEpoch': 10,
            }),
          ),
          (_) {},
        );

    expect(
      received?.route,
      const GlobalLookupRoute.desktop(routeEpoch: 2, lookupEpoch: 3),
    );
  });
}
