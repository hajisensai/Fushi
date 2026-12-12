import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/platform/gal_hook_text_overlay_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String channelName = 'app.fushi.reader/gal_hook_text';
  const MethodChannel channel = MethodChannel(channelName);
  const MethodCodec codec = StandardMethodCodec();

  Future<void> invokeFromNative(String method, [Object? arguments]) async {
    final ByteData data = codec.encodeMethodCall(MethodCall(method, arguments));
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(channelName, data, (_) {});
  }

  setUp(() => GalHookTextOverlayChannel.platformOverride = true);

  tearDown(() {
    GalHookTextOverlayChannel.clearEventHandlers();
    GalHookTextOverlayChannel.platformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test(
    'lookup callback preserves exact line id, text, and character index',
    () async {
      String? lineId;
      String? text;
      int? index;
      Rect? wordRect;
      GalHookTextOverlayChannel.setEventHandlers(
        onLookupText: (String id, String value, int valueIndex, Rect? rect) {
          lineId = id;
          text = value;
          index = valueIndex;
          wordRect = rect;
        },
      );

      await invokeFromNative('lookupText', <String, Object?>{
        'lineId': 'line-42',
        'text': 'これは本だ',
        'index': 3,
      });

      expect(lineId, 'line-42');
      expect(text, 'これは本だ');
      expect(index, 3);
      expect(wordRect, isNull, reason: '老 native 不带词矩形时必须回落到光标定位，不能伪造锚点');
    },
  );

  test('被点词的屏幕矩形随查词事件送达，作为查词卡锚点', () async {
    Rect? wordRect;
    GalHookTextOverlayChannel.setEventHandlers(
      onLookupText: (String id, String value, int valueIndex, Rect? rect) {
        wordRect = rect;
      },
    );

    await invokeFromNative('lookupText', <String, Object?>{
      'lineId': 'line-7',
      'text': 'これは本だ',
      'index': 3,
      'wordLeft': 320.5,
      'wordTop': 880.0,
      'wordWidth': 28.0,
      'wordHeight': 34.0,
    });

    expect(wordRect, const Rect.fromLTWH(320.5, 880.0, 28.0, 34.0));

    // 退化矩形（native 未命中字形）同样按「没有锚点」处理。
    await invokeFromNative('lookupText', <String, Object?>{
      'lineId': 'line-7',
      'text': 'これは本だ',
      'index': 3,
      'wordLeft': 10.0,
      'wordTop': 10.0,
      'wordWidth': 0.0,
      'wordHeight': 0.0,
    });
    expect(wordRect, isNull);
  });

  test('toolbar and native window state events are forwarded', () async {
    final List<String> events = <String>[];
    GalHookTextWindowRect? rect;
    GalHookTextOverlayChannel.setEventHandlers(
      onToggleFollow: () => events.add('follow'),
      onTogglePassThrough: () => events.add('pass'),
      onToggleTransparency: () => events.add('transparent'),
      onOpenWorkbench: () => events.add('workbench'),
      onClose: () => events.add('close'),
      onLockChanged: (bool locked) => events.add('lock:$locked'),
      onPassThroughChanged: (bool value) => events.add('passThrough:$value'),
      onBoundsChanged: (GalHookTextWindowRect value) => rect = value,
    );

    await invokeFromNative('toggleFollow');
    await invokeFromNative('togglePassThrough');
    await invokeFromNative('toggleTransparency');
    await invokeFromNative('openWorkbench');
    await invokeFromNative('close');
    await invokeFromNative('lockChanged', <String, Object?>{'locked': true});
    // BUG-951: native 拒绝进入穿透时的对账事件，Dart 必须收得到。
    await invokeFromNative('passThroughChanged', <String, Object?>{
      'passThrough': false,
    });
    await invokeFromNative('windowRectChanged', <String, Object?>{
      'left': 10,
      'top': 20,
      'width': 900,
      'height': 140,
    });

    expect(events, <String>[
      'follow',
      'pass',
      'transparent',
      'workbench',
      'close',
      'lock:true',
      'passThrough:false',
    ]);
    expect(rect?.toMap(), <String, Object?>{
      'left': 10,
      'top': 20,
      'width': 900,
      'height': 140,
    });
  });

  test('show sends restored bounds and Hook defaults', () async {
    MethodCall? captured;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          captured = call;
          return true;
        });

    final bool shown = await GalHookTextOverlayChannel.show(
      rect: const GalHookTextWindowRect(
        left: 12,
        top: 34,
        width: 800,
        height: 180,
      ),
      fontFamily: 'Klee One',
      fontPath: r'C:\fonts\klee.ttf',
      letterSpacing: 1.5,
      lineHeight: 1.25,
      bold: false,
      textAlignment: 'left',
      textColor: 0xFF112233,
      bgColor: 0x80445566,
      outlineColor: 0xCC010203,
      outlineWidth: 2.5,
      textPadding: 32,
      cornerRadius: 18,
      passThrough: true,
      locked: true,
    );

    expect(shown, isTrue);
    expect(captured?.method, 'show');
    final Map<Object?, Object?> args =
        captured?.arguments as Map<Object?, Object?>;
    expect(args['windowWidth'], 900.0);
    expect(args['windowHeight'], 140.0);
    expect(args['fontFamily'], 'Klee One');
    expect(args['fontPath'], r'C:\fonts\klee.ttf');
    expect(args['letterSpacing'], 1.5);
    expect(args['lineHeight'], 1.25);
    expect(args['bold'], isFalse);
    expect(args['textAlignment'], 1);
    expect(args['textColor'], 0xFF112233);
    expect(args['bgColor'], 0x80445566);
    expect(args['outlineColor'], 0xCC010203);
    expect(args['outlineWidth'], 2.5);
    expect(args['textPadding'], 32);
    expect(args['cornerRadius'], 18);
    expect(args['clickLookupEnabled'], isTrue);
    expect(args['left'], 12);
    expect(args['top'], 34);
    expect(args['width'], 800);
    expect(args['height'], 180);
    expect(args['passThrough'], isTrue);
    expect(args['locked'], isTrue);
    // 缺省是 hook 槽表、识别未暂停。
    expect(args['toolbarProfile'], 'hook');
    expect(args['ocrPaused'], isFalse);
  });

  test('OCR 游戏模式槽表：show 与 setToolbarMode 同一组字段，OCR 两颗键转发', () async {
    final List<MethodCall> calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          calls.add(call);
          return true;
        });
    await GalHookTextOverlayChannel.show(
      ocrToolbar: true,
      ocrPaused: true,
      slotTooltips: const <String>['a', 'b'],
      slotLabels: const <String>['x', 'y'],
    );
    await GalHookTextOverlayChannel.setToolbarMode(
      ocrToolbar: false,
      ocrPaused: false,
      slotTooltips: const <String>['c'],
      slotLabels: const <String>['z'],
    );
    final Map<Object?, Object?> shown =
        calls.first.arguments as Map<Object?, Object?>;
    expect(shown['toolbarProfile'], 'ocr');
    expect(shown['ocrPaused'], isTrue);
    expect(shown['slotTooltips'], <String>['a', 'b']);
    expect(shown['slotLabels'], <String>['x', 'y']);
    expect(calls.last.method, 'setToolbarMode');
    expect(calls.last.arguments, <String, Object?>{
      'toolbarProfile': 'hook',
      'ocrPaused': false,
      'slotTooltips': <String>['c'],
      'slotLabels': <String>['z'],
    });

    final List<String> events = <String>[];
    GalHookTextOverlayChannel.setEventHandlers(
      onToggleOcrPause: () => events.add('ocrPause'),
      onAdjustOcrRegion: () => events.add('ocrRegion'),
    );
    await invokeFromNative('toggleOcrPause');
    await invokeFromNative('adjustOcrRegion');
    expect(events, <String>['ocrPause', 'ocrRegion']);
  });

  test(
    'state setters keep following, pass-through, and lock independent',
    () async {
      final List<MethodCall> calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            calls.add(call);
            return null;
          });

      await GalHookTextOverlayChannel.setFollowing(false);
      await GalHookTextOverlayChannel.setPassThrough(true);
      await GalHookTextOverlayChannel.setLocked(true);

      expect(calls.map((MethodCall call) => call.method), <String>[
        'setFollowing',
        'setPassThrough',
        'setLocked',
      ]);
      expect(calls[0].arguments, <String, Object?>{'following': false});
      expect(calls[1].arguments, <String, Object?>{'enabled': true});
      expect(calls[2].arguments, <String, Object?>{'locked': true});
    },
  );
}
