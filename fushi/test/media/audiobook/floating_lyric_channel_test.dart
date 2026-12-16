import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/floating_lyric_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String channelName = 'app.fushi.reader/floating_lyric';
  const MethodCodec codec = StandardMethodCodec();

  setUp(() {
    FloatingLyricChannel.platformOverride = true;
  });

  Future<void> invokeFromNative(String method, [Object? arguments]) async {
    final ByteData data = codec.encodeMethodCall(MethodCall(method, arguments));
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(channelName, data, (_) {});
  }

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(channelName), null);
    FloatingLyricChannel.clearEventHandlers();
    FloatingLyricChannel.platformOverride = null;
  });

  group('FloatingLyricChannel native events', () {
    test('forwards lookup text and index from the overlay', () async {
      String? lookupText;
      int? lookupIndex;
      FloatingLyricChannel.setEventHandlers(
        onLookupText: (text, index, wordRect) {
          lookupText = text;
          lookupIndex = index;
        },
      );

      await invokeFromNative('lookupText', <String, Object?>{
        'text': 'abcdef',
        'index': 2,
      });

      expect(lookupText, 'abcdef');
      expect(lookupIndex, 2);
    });

    test(
      'native-owned lookup window: shown / closed reach the host in pairs',
      () async {
        final List<String> calls = <String>[];
        void shown() => calls.add('shown');
        void closed() => calls.add('closed');
        FloatingLyricChannel.setEventHandlers(
          onLookupShown: shown,
          onLookupClosed: closed,
        );

        // 连点两个词：原生可能再报一次显示，宿主只看到一次。
        await invokeFromNative('lookupShown');
        await invokeFromNative('lookupShown');
        // 同一宿主重接线不结束这次查词。
        FloatingLyricChannel.setEventHandlers(
          onLookupShown: shown,
          onLookupClosed: closed,
        );
        expect(calls, <String>['shown']);

        await invokeFromNative('lookupClosed');
        await invokeFromNative('lookupClosed');
        expect(calls, <String>['shown', 'closed']);
      },
    );

    test('native-owned lookup window: hiding the overlay or handing it to '
        'another host closes the open lookup for the old host', () async {
      final List<String> calls = <String>[];
      FloatingLyricChannel.setEventHandlers(
        onLookupClosed: () => calls.add('a-closed'),
      );
      await invokeFromNative('lookupShown');
      // 音乐 ↔ 有声书换手。
      FloatingLyricChannel.setEventHandlers(
        onLookupClosed: () => calls.add('b-closed'),
      );
      expect(calls, <String>['a-closed']);

      await invokeFromNative('lookupShown');
      FloatingLyricChannel.clearEventHandlers();
      expect(calls, <String>['a-closed', 'b-closed']);

      // 没有开着的查词窗时拆 handler 不报。
      FloatingLyricChannel.setEventHandlers(
        onLookupClosed: () => calls.add('c-closed'),
      );
      FloatingLyricChannel.clearEventHandlers();
      expect(calls, <String>['a-closed', 'b-closed']);
    });

    test('forwards overlay playback controls', () async {
      final List<String> calls = <String>[];
      FloatingLyricChannel.setEventHandlers(
        onPreviousCue: () {
          calls.add('previous');
        },
        onPlayPause: () {
          calls.add('playPause');
        },
        onNextCue: () {
          calls.add('next');
        },
        onClose: () {
          calls.add('close');
        },
      );

      await invokeFromNative('previousCue');
      await invokeFromNative('playPause');
      await invokeFromNative('nextCue');
      await invokeFromNative('close');

      expect(calls, <String>['previous', 'playPause', 'next', 'close']);
    });

    test('sends highlight range to the overlay', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(channelName), (
            call,
          ) async {
            capturedCall = call;
            return null;
          });

      await FloatingLyricChannel.highlight(start: 2, length: 3);

      expect(capturedCall?.method, 'highlight');
      expect(capturedCall?.arguments, <String, Object?>{
        'start': 2,
        'length': 3,
      });
    });

    test('sends localized labels to the overlay', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(channelName), (
            call,
          ) async {
            capturedCall = call;
            return null;
          });

      await FloatingLyricChannel.updateLabels(
        previous: 'Previous',
        playPause: 'Play',
        next: 'Next',
        lock: 'Lock',
        unlock: 'Unlock',
        close: 'Close',
      );

      expect(capturedCall?.method, 'updateLabels');
      expect(capturedCall?.arguments, <String, Object?>{
        'previous': 'Previous',
        'playPause': 'Play',
        'next': 'Next',
        'lock': 'Lock',
        'unlock': 'Unlock',
        'close': 'Close',
      });
    });

    test('sends playback state to the overlay', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(channelName), (
            call,
          ) async {
            capturedCall = call;
            return null;
          });

      await FloatingLyricChannel.setPlaybackState(playing: true);

      expect(capturedCall?.method, 'setPlaybackState');
      expect(capturedCall?.arguments, <String, Object?>{'playing': true});
    });

    test('sends themed style colors to the overlay', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(channelName), (
            call,
          ) async {
            capturedCall = call;
            return null;
          });

      await FloatingLyricChannel.updateStyle(
        fontSize: 18,
        textColor: 0xFF112233,
        bgColor: 0xCC445566,
        buttonTextColor: 0xFF778899,
        buttonBgColor: 0x33112233,
        highlightColor: 0x80445566,
        activeColor: 0xFFABCDEF,
      );

      expect(capturedCall?.method, 'updateStyle');
      expect(capturedCall?.arguments, <String, Object?>{
        'fontSize': 18.0,
        'textColor': 0xFF112233,
        'bgColor': 0xCC445566,
        'buttonTextColor': 0xFF778899,
        'buttonBgColor': 0x33112233,
        'highlightColor': 0x80445566,
        'activeColor': 0xFFABCDEF,
        // TODO-708 P2: 圆角半径 / 窗宽默认哨兵 0（缺省=平台原生观感）。
        'cornerRadius': 0,
        'windowWidth': 0,
      });
    });

    test('starts overlay with themed style and click lookup state', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(channelName), (
            call,
          ) async {
            capturedCall = call;
            return true;
          });

      final bool result = await FloatingLyricChannel.show(
        fontSize: 19,
        textColor: 0xFF010203,
        bgColor: 0xCC040506,
        buttonTextColor: 0xFF070809,
        buttonBgColor: 0x330A0B0C,
        highlightColor: 0x80112233,
        activeColor: 0xFF445566,
        locked: true,
        clickLookupEnabled: false,
      );

      expect(result, isTrue);
      expect(capturedCall?.method, 'show');
      expect(capturedCall?.arguments, <String, Object?>{
        'fontSize': 19.0,
        'textColor': 0xFF010203,
        'bgColor': 0xCC040506,
        'buttonTextColor': 0xFF070809,
        'buttonBgColor': 0x330A0B0C,
        'highlightColor': 0x80112233,
        'activeColor': 0xFF445566,
        // TODO-708 P2: 圆角半径 / 窗宽默认哨兵 0（缺省=平台原生观感）。
        'cornerRadius': 0,
        'windowWidth': 0,
        'clickLookupEnabled': false,
        // 桌面富文本浮窗的窗口能力参数。穿透 / 置顶按会话复位（不继承上一次的
        // 状态）：留着上一次的穿透态，用户这一次会发现浮窗完全点不动而看不出
        // 为什么。Android 系统 overlay 读不到这几个 key，多传是无害的 no-op。
        'passThrough': false,
        'topmost': true,
        'hoverAutoLookup': false,
        'locked': true,
      });
    });

    test('show does not reset native lock state by default', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(channelName), (
            call,
          ) async {
            capturedCall = call;
            return true;
          });

      final bool result = await FloatingLyricChannel.show();

      expect(result, isTrue);
      expect(capturedCall?.method, 'show');
      expect(capturedCall?.arguments, isA<Map<Object?, Object?>>());
      expect(
        capturedCall?.arguments as Map<Object?, Object?>,
        isNot(containsPair('locked', false)),
      );
    });

    // TODO-708 P4: updateText 携带当前行块内区间（多行上下文）。
    test(
      'updateText carries current-line range for multi-line context',
      () async {
        MethodCall? capturedCall;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(const MethodChannel(channelName), (
              call,
            ) async {
              capturedCall = call;
              return null;
            });

        await FloatingLyricChannel.updateText(
          '前行\n当前行\n后行',
          currentLineStart: 3,
          currentLineLength: 3,
        );

        expect(capturedCall?.method, 'updateText');
        expect(capturedCall?.arguments, <String, Object?>{
          'text': '前行\n当前行\n后行',
          'currentLineStart': 3,
          'currentLineLength': 3,
        });
      },
    );

    // TODO-708 P4: 缺省参数 = 无行标记 (-1, 0)，与 N=0（今天单行）语义一致。
    test('updateText defaults to no-line-marker range (-1, 0)', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(channelName), (
            call,
          ) async {
            capturedCall = call;
            return null;
          });

      await FloatingLyricChannel.updateText('単行');

      expect(capturedCall?.method, 'updateText');
      expect(capturedCall?.arguments, <String, Object?>{
        'text': '単行',
        'currentLineStart': -1,
        'currentLineLength': 0,
      });
    });

    test('sends click lookup state to the overlay', () async {
      MethodCall? capturedCall;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(channelName), (
            call,
          ) async {
            capturedCall = call;
            return null;
          });

      await FloatingLyricChannel.setClickLookupEnabled(false);

      expect(capturedCall?.method, 'setClickLookupEnabled');
      expect(capturedCall?.arguments, <String, Object?>{'enabled': false});
    });
  });

  group('floating-lyric platform predicates', () {
    // 平台判据的唯一真相源：isSupported 与所有入口都经它（源码守卫在
    // test/reader/reader_quick_settings_floating_lyric_test.dart）。
    test('native back-end exists on Android, Windows, macOS and Linux', () {
      expect(floatingLyricBackendAvailableOn('android'), isTrue);
      expect(floatingLyricBackendAvailableOn('windows'), isTrue);
      expect(floatingLyricBackendAvailableOn('macos'), isTrue);
      expect(floatingLyricBackendAvailableOn('linux'), isTrue);
      expect(floatingLyricBackendAvailableOn('ios'), isFalse);
      expect(floatingLyricBackendAvailableOn('fuchsia'), isFalse);
    });

    test('desktop rich window (extended style + auto line count) is Windows, '
        'macOS and Linux', () {
      expect(floatingLyricDesktopWindowOn('windows'), isTrue);
      expect(floatingLyricDesktopWindowOn('macos'), isTrue);
      expect(floatingLyricDesktopWindowOn('linux'), isTrue);
      expect(floatingLyricDesktopWindowOn('android'), isFalse);
    });

    test('vertical text stays Windows-only (macOS / Linux back-ends have no '
        'vertical layout)', () {
      expect(floatingLyricVerticalTextOn('windows'), isTrue);
      expect(floatingLyricVerticalTextOn('macos'), isFalse);
      expect(floatingLyricVerticalTextOn('linux'), isFalse);
      expect(floatingLyricVerticalTextOn('android'), isFalse);
    });

    test('platformOverride still wins over the host OS', () {
      FloatingLyricChannel.platformOverride = false;
      expect(FloatingLyricChannel.supported, isFalse);
      FloatingLyricChannel.platformOverride = true;
      expect(FloatingLyricChannel.supported, isTrue);
    });
  });
}
