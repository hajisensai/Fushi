import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/misc/channel_constants.dart';
import 'package:fushi/src/utils/window_caption_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final MethodChannel channel = FushiChannels.window.debugMethodChannel;
  final List<MethodCall> calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          calls.add(call);
          return true;
        });
  });

  tearDown(() {
    debugFushiChannelPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('setWindowIcon 在 Windows 上以 path 调 setWindowIcon 并回传 bool', () async {
    debugFushiChannelPlatformOverride = FushiChannelPlatform.windows;

    final bool ok = await WindowCaptionChannel.setWindowIcon('C:/x/icon.png');

    expect(ok, isTrue);
    expect(calls.single.method, FushiWindowMethods.setWindowIcon.name);
    expect((calls.single.arguments as Map)['path'], 'C:/x/icon.png');
  });

  test('清单里当前平台没有 setWindowIcon 的原生实现 → 返回 false 且不触达通道', () async {
    for (final FushiChannelPlatform p in FushiChannelPlatform.values) {
      if (FushiWindowMethods.setWindowIcon.platforms.contains(p)) continue;
      debugFushiChannelPlatformOverride = p;

      final bool ok = await WindowCaptionChannel.setWindowIcon('/tmp/icon.png');

      expect(ok, isFalse, reason: p.name);
    }
    expect(calls, isEmpty);
  });
}
