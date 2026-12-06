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

/// BUG-1315 的**另一个方向**：放开无线程身份的行时不能连带放开「已选线程」这一支。
///
/// 修 BUG-1315 时容易把谓词写成「无身份行无条件放行」。那样一来，用户已经显式选定
/// 一条引擎线程后，同时挂着的 WebSocket / Textractor 端点仍会把平行文本推进正式消费面：
/// 浮窗的 `latest` 在两个来源之间跳，而无身份行没有 `textEventId`（只有引擎行会写
/// `_lineTextEventIdCache`），逐句语音配对只能退回时间戳兜底窗 —— BUG-1159 的失败链。
///
/// 本守卫钉住「选了哪条线程就只看哪条」这条 v12 之前就成立、且 BUG-1315 不该动的不变量。
class _IsolationTestEngine extends EngineHookGalAudioSource {
  _IsolationTestEngine()
    : super(targetPid: 0, launchExe: null, injectorPath: 'fake.exe');

  @override
  Future<PcmFormat?> start() async => const PcmFormat(
    sampleRate: 44100,
    channels: 1,
    bitsPerSample: 16,
    isFloat: false,
  );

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

void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('app.fushi.reader/gal_hook_text');
  late TexthookerService textService;
  late GalHookSessionController session;
  late GalHookTextOverlayController controller;

  int lookupRequestSeq = 0;

  setUp(() {
    lookupRequestSeq = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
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
          }) => _IsolationTestEngine(),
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

  Future<void> waitUntil(bool Function() done) async {
    await untilReal(done, what: 'done()');
  }

  test('已选定引擎线程后，WebSocket 无身份行不得混进浮窗与正式消费面', () async {
    await controller.start(appModel: await memoryPrefsAppModel());
    await session.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 77, pid: 1234, title: 'Game'),
    );
    expect(await session.selectTextThread(11, threadKey: 'luna:first'), isTrue);

    final TexthookerLineEntry hooked = textService.appendLine(
      '引擎线程台词',
      source: TexthookerLineSource.engineHook,
      textThreadKey: 'luna:first',
      nativeTextThreadId: 11,
    )!;
    await waitUntil(() => controller.displayedLineId == hooked.id);
    expect(controller.displayedLineId, hooked.id, reason: '前提：选中线程的行已上屏');

    // 浮窗显示过的每一行都记下来：无身份行哪怕只闪一帧也算混进来了。
    final List<String?> displayed = <String?>[];
    void recordDisplayed() => displayed.add(controller.displayedLineId);
    controller.addListener(recordDisplayed);
    addTearDown(() => controller.removeListener(recordDisplayed));

    // 同一时刻另有一个 WebSocket / Textractor 端点在喂无身份行。
    final TexthookerLineEntry anonymous = textService.appendLine(
      'Textractor 平行文本',
      source: TexthookerLineSource.websocket,
    )!;
    // 「无身份行没上屏」是个否定结论，没有状态可等。等的是它**之后**追加的一行选中线程
    // 的台词上屏：行按追加顺序消费，屏障行上屏时无身份行一定已经处理完（放行或让位）。
    // （b906b2a46b 把这里的轮数封顶循环换成只看状态的等待时，条件照抄成了
    // 「等无身份行上屏」——那正是本守卫要钉死不发生的事，用例因此恒等到超时。）
    final TexthookerLineEntry barrier = textService.appendLine(
      '引擎线程下一句',
      source: TexthookerLineSource.engineHook,
      textThreadKey: 'luna:first',
      nativeTextThreadId: 11,
    )!;
    // 屏障：行按追加顺序消费，屏障行上屏时无身份行已处理完（见上）。
    await waitUntil(() => controller.displayedLineId == barrier.id);

    expect(
      session.selectedSessionLines.map((TexthookerLineEntry e) => e.id),
      <String>[hooked.id, barrier.id],
      reason: '已选线程时无身份行必须让位，否则逐句配对退回时间戳兜底窗（BUG-1159 失败链）',
    );
    expect(
      displayed,
      isNot(contains(anonymous.id)),
      reason: '浮窗的 latest 不得在两个来源之间跳',
    );
    expect(
      session.workbenchLines.map((TexthookerLineEntry e) => e.id),
      <String>[hooked.id, barrier.id],
      reason: '工作台与浮窗必须同一份可发布集合',
    );
  });

  test('未选定任何线程时，WebSocket 无身份行仍然发布（BUG-1315 正方向不被本守卫削弱）', () async {
    await controller.start(appModel: await memoryPrefsAppModel());
    await session.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 77, pid: 1234, title: 'Game'),
    );

    final TexthookerLineEntry anonymous = textService.appendLine(
      'Textractor 独立文本',
      source: TexthookerLineSource.websocket,
    )!;
    await waitUntil(() => controller.displayedLineId == anonymous.id);

    expect(controller.displayedLineId, anonymous.id);
    expect(
      session.selectedSessionLines.map((TexthookerLineEntry e) => e.id),
      <String>[anonymous.id],
    );
  });
}
