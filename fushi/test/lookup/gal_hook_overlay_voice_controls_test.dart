import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/mining/galgame_japanese_locale.dart';
import 'package:fushi/src/lookup/gal_hook_text_overlay_controller.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/galgame_audio_encode.dart';
import 'package:fushi/src/mining/galgame_audio_source.dart';
import 'package:fushi/src/mining/window_capture_channel.dart';
import 'package:fushi/src/platform/gal_hook_text_overlay_channel.dart';
import 'package:fushi/src/sync/texthooker_service.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/real_until.dart';

/// 浮窗语音控件（「重播」/「重播并录音」）：native 按钮 → Dart 分发 → 状态回推。
void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('app.fushi.reader/gal_hook_text');
  late List<MethodCall> nativeCalls;
  late TexthookerService textService;
  late GalHookSessionController session;
  late GalHookTextOverlayController controller;

  int lookupRequestSeq = 0;

  setUp(() {
    lookupRequestSeq = 0;
    nativeCalls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          nativeCalls.add(call);
          if (call.method == 'show' || call.method == 'isShowing') return true;
          if (call.method.startsWith('galLookup')) {
            // 真 runner 对每条查词控制面调用都给显式 ack（ok + 单调递增的
            // requestSeq）。会话换代时 GalHookTextOverlayController 要拿到这份 ack 才
            // 算旧路线已退役；假 runner 不答就把台词浮窗一并连坐掉了。
            return <String, Object?>{
              'ok': true,
              'requestSeq': ++lookupRequestSeq,
              'appliedSeq': lookupRequestSeq,
            };
          }
          return null;
        });
    GalHookTextOverlayChannel.platformOverride = true;
    textService = TexthookerService.test();
    session = GalHookSessionController(
      textService: textService,
      isWindows: true,
      targetWow64Probe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'fake.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => _VoiceTestEngine(),
      loopbackSourceFactory: _VoiceTestLoopback.new,
      endpointStatusLoader: () => const [],
    );
    controller = GalHookTextOverlayController.test(
      session: session,
      preferenceReader: (String key, {required Object? defaultValue}) =>
          defaultValue,
      preferenceWriter: (String key, Object? value) async {},
    );
  });

  tearDown(() async {
    await controller.stopForTesting();
    await session.close();
    GalHookTextOverlayChannel.platformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  /// 模拟 native 按钮：等 Dart 侧的分发回调**答复完**才返回（答复在处理函数整个 await
  /// 完之后才发），之后断言「没进入某状态」时不用再等一会儿。
  Future<void> invokeNative(String method) async {
    final Completer<void> replied = Completer<void>();
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(MethodCall(method)),
          (_) => replied.complete(),
        );
    await replied.future;
  }

  Future<void> waitUntil(bool Function() done) async {
    await untilReal(done, what: 'done()');
  }

  /// 最近一次推给浮窗的语音控件状态（还没推过是 null）。
  Map<Object?, Object?>? pushedVoiceState() {
    final Iterable<MethodCall> pushes = nativeCalls.where(
      (MethodCall call) => call.method == 'setVoiceState',
    );
    return pushes.isEmpty
        ? null
        : pushes.last.arguments as Map<Object?, Object?>;
  }

  Future<TexthookerLineEntry> showFirstLine() async {
    await controller.start(appModel: await memoryPrefsAppModel());
    await session.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 77, pid: 1234, title: 'Game'),
    );
    final TexthookerLineEntry line = textService.appendLine(
      '補録テスト台詞',
      source: TexthookerLineSource.websocket,
    )!;
    await waitUntil(() => controller.displayedLineId == line.id);
    return line;
  }

  test('native 的 recaptureVoice 按钮开启补录窗口并把状态推回浮窗', () async {
    final TexthookerLineEntry line = await showFirstLine();

    await invokeNative('recaptureVoice');
    // 终态是「补录已开且已推回浮窗」：session 先进补录态，提示之后才推 setVoiceState
    // （recaptureCurrentLine），只等前者会读到还没推的浮窗状态。
    await waitUntil(
      () => session.isRecapturing && pushedVoiceState()?['recapturing'] == true,
    );

    expect(session.recapturingLineId, line.id);
    expect(controller.isRecapturing, isTrue);
    expect(pushedVoiceState()!['recapturing'], isTrue);

    // 再点一次 = 立即收束；状态必须回推成静止态。
    await invokeNative('recaptureVoice');
    await waitUntil(
      () =>
          !session.isRecapturing && pushedVoiceState()?['recapturing'] == false,
    );
    expect(session.isRecapturing, isFalse);
    expect(pushedVoiceState()!['recapturing'], isFalse);
  });

  test('没有可播语音时 replayVoice 不进入试听态', () async {
    await showFirstLine();

    await invokeNative('replayVoice');

    expect(controller.isReplaying, isFalse);
    expect(
      nativeCalls.where(
        (MethodCall call) =>
            call.method == 'setVoiceState' &&
            (call.arguments as Map<Object?, Object?>)['replaying'] == true,
      ),
      isEmpty,
    );
  });
}

class _VoiceTestEngine extends EngineHookGalAudioSource {
  _VoiceTestEngine()
    : super(targetPid: 0, launchExe: null, injectorPath: 'fake.exe');

  @override
  bool get textHookReady => true;

  @override
  Future<PcmFormat?> start() async => null;

  @override
  Future<bool> refreshReadiness() async => false;

  @override
  Future<GalTextPoll?> pollText(int sinceSeq) async =>
      const GalTextPoll(count: 0, lines: <GalHookedLine>[]);

  @override
  Future<bool> selectTextThread(int? threadId) async => true;

  @override
  Future<Uint8List?> grabPairedVoiceBytes(
    int textTsMs, {
    required String outputExtension,
    int? textEventId,
    String? resourceId,
    bool allowLatestSessionFallback = true,
  }) async => null;

  @override
  Future<void> stop() async {}
}

class _VoiceTestLoopback extends LoopbackGalAudioSource {
  @override
  Future<PcmFormat?> start() async => const PcmFormat(
    sampleRate: 44100,
    channels: 2,
    bitsPerSample: 16,
    isFloat: false,
  );

  @override
  Future<void> stop() async {}

  @override
  Future<GalAudioSlice?> grabRecent(int backMs) async => null;
}
