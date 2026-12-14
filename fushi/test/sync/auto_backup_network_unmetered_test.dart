import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/auto_backup/backup_folder_platform.dart'
    show currentNetworkUnmetered;
import 'package:fushi_platform/fushi_channels.dart';

/// 云端副本「只在不计流量的网络上传」的判据（#4465 审查：iOS 不能再拿 en0 有没有 IPv4 判断，
/// 个人热点 / 低数据模式的 Wi-Fi 要算计流量）。判断交给原生 `network_status.isUnmetered`
/// （iOS `NWPath` 的 isExpensive / isConstrained，Android `isActiveNetworkMetered`），Dart 只认
/// 它的回答；原生答不出来一律按计流量。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final MethodChannel channel = FushiChannels.networkStatus.debugMethodChannel;
  final List<String> calls = <String>[];

  void answer(Object? Function() reply) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          calls.add(call.method);
          return reply();
        });
  }

  setUp(calls.clear);

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    debugFushiChannelPlatformOverride = null;
    debugDefaultTargetPlatformOverride = null;
    debugResetFushiAndroidEngine();
  });

  test('iOS：照原生的回答（热点 / 低数据模式由原生判成计流量）', () async {
    debugFushiChannelPlatformOverride = FushiChannelPlatform.ios;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    answer(() => false);
    expect(await currentNetworkUnmetered(), isFalse);
    answer(() => true);
    expect(await currentNetworkUnmetered(), isTrue);
    expect(calls, <String>[
      FushiNetworkStatusMethods.isUnmetered.name,
      FushiNetworkStatusMethods.isUnmetered.name,
    ]);
  });

  test('原生报错 / 回空：按计流量', () async {
    debugFushiChannelPlatformOverride = FushiChannelPlatform.ios;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    answer(() => throw PlatformException(code: 'INTERNAL'));
    expect(await currentNetworkUnmetered(), isFalse);
    answer(() => null);
    expect(await currentNetworkUnmetered(), isFalse);
  });

  test('Android 主引擎走原生；副引擎没有这条通道，按计流量、不发调用', () async {
    debugFushiChannelPlatformOverride = FushiChannelPlatform.android;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    answer(() => true);
    declareFushiAndroidEngine(FushiAndroidEngine.main);
    expect(await currentNetworkUnmetered(), isTrue);
    declareFushiAndroidEngine(FushiAndroidEngine.popup);
    expect(await currentNetworkUnmetered(), isFalse);
    expect(calls, hasLength(1));
  });

  test('桌面没有原生判断：算不计流量、不发调用', () async {
    debugFushiChannelPlatformOverride = FushiChannelPlatform.windows;
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    answer(() => false);
    expect(await currentNetworkUnmetered(), isTrue);
    expect(calls, isEmpty);
  });
}
