import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/gal_attached_text_controller.dart';
import 'package:fushi/src/lookup/gal_lookup_surface_profile.dart';
import 'package:fushi/src/mining/galgame_japanese_locale.dart';
import 'package:fushi/src/lookup/gal_hook_text_overlay_controller.dart';
import 'package:fushi/src/lookup/gal_lookup_calibration_capture.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/galgame_audio_encode.dart';
import 'package:fushi/src/mining/galgame_audio_source.dart';
import 'package:fushi/src/mining/window_capture_channel.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/gal_hook_text_overlay_channel.dart';
import 'package:fushi/src/sync/texthooker_service.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/real_until.dart';

class _OverlayTestEngine extends EngineHookGalAudioSource {
  _OverlayTestEngine()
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

Future<void> _waitUntil(bool Function() done) async {
  await untilReal(done, what: 'asynchronous overlay state did not settle');
}

void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('app.fushi.reader/gal_hook_text');
  late List<MethodCall> nativeCalls;
  late TexthookerService textService;
  late GalHookSessionController session;
  late GalHookTextOverlayController controller;
  late Map<String, Object?> preferences;
  late bool nativeShowing;
  late int lookupRequestSeq;

  // 真 runner 对每条查词控制面调用都给显式 ack（`ok` + 单调递增的
  // `requestSeq`）。会话换代时 GalHookTextOverlayController 要求拿到这份
  // 显式 ack 才算旧路线已退役；假 runner 不答就等于把台词浮窗连坐掉，
  // 那是 harness 缺口、不是被测行为。
  Map<String, Object?> lookupAck() => <String, Object?>{
    'ok': true,
    'requestSeq': ++lookupRequestSeq,
    'appliedSeq': lookupRequestSeq,
  };

  // 上面的默认 ack 覆盖的是「runner 正常应答」这一种。runner 还有一整类**明确
  // 错误**回执（控制环满 -> control_rejected、mapping 未开 -> not_open …），
  // 那不是 harness 缺口而是真实现网状态。单条用例把这个置上就能验证：查词侧
  // 拿到错误回执时，台词浮窗必须照常显示。
  Map<String, Object?>? geometryAdmissionOverride;
  Map<String, Object?>? attachedInspectionOverride;

  setUp(() {
    nativeCalls = <MethodCall>[];
    preferences = <String, Object?>{};
    nativeShowing = false;
    lookupRequestSeq = 0;
    geometryAdmissionOverride = null;
    attachedInspectionOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          nativeCalls.add(call);
          if (call.method == 'attachedInspectTarget' &&
              attachedInspectionOverride != null) {
            return attachedInspectionOverride;
          }
          if (call.method == 'show') {
            nativeShowing = true;
            return true;
          }
          if (call.method == 'hide') nativeShowing = false;
          if (call.method == 'isShowing') return nativeShowing;
          if (call.method == 'galLookupSetGeometryAdmission' &&
              geometryAdmissionOverride != null) {
            return geometryAdmissionOverride;
          }
          if (call.method.startsWith('galLookup')) return lookupAck();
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
          }) => _OverlayTestEngine(),
      endpointStatusLoader: () => const [],
    );
    controller = GalHookTextOverlayController.test(
      session: session,
      preferenceReader: (String key, {required Object? defaultValue}) =>
          preferences[key] ?? defaultValue,
      preferenceWriter: (String key, Object? value) async {
        preferences[key] = value;
      },
    );
  });

  tearDown(() async {
    await controller.stopForTesting();
    await session.close();
    GalHookTextOverlayChannel.platformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> startSession() async {
    await session.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 77, pid: 1234, title: 'Game'),
    );
  }

  /// 模拟 native → Dart 的事件推送（runner 在 WM_NCDESTROY 里发的那条）。
  Future<void> emitFromNative(String method) async {
    const StandardMethodCodec codec = StandardMethodCodec();
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          channel.name,
          codec.encodeMethodCall(MethodCall(method)),
          (_) {},
        );
  }

  test(
    'BUG-2154 native input waits for the current shield handshake',
    () async {
      preferences['gal_hook_ingame_lookup_enabled'] = true;
      attachedInspectionOverride = <String, Object?>{
        'status': 'shieldHandshakePending',
        'exePath': r'C:\Games\Sample\game.exe',
        'exeSha256':
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
        'referenceClient': const GalLookupReferenceClientV1(
          widthPx: 1920,
          heightPx: 1080,
          dpi: 96,
        ).toJson(),
        'providerKind': 2,
        'providerId': 3,
        'providerStatus': 1,
        'shield': <String, Object?>{'available': true, 'statusFlags': 0x02},
      };
      List<bool> nativeInputWrites() => nativeCalls
          .where(
            (MethodCall call) => call.method == 'galLookupSetGeometryAdmission',
          )
          .map(
            (MethodCall call) =>
                (call.arguments
                    as Map<Object?, Object?>)['nativeInputAllowed'] ==
                true,
          )
          .toList();
      await controller.start(appModel: await memoryPrefsAppModel());
      await startSession();
      textService.appendLine('テスト', source: TexthookerLineSource.websocket);
      await _waitUntil(
        () =>
            controller.attachedText.status == GalAttachedTextStatus.suspended &&
            nativeInputWrites().isNotEmpty,
      );
      expect(nativeInputWrites(), everyElement(isFalse));
      expect(controller.attachedText.profile, isNull);
      expect(controller.attachedText.needsUnsafeRiskAcceptance, isFalse);

      void emitShieldState(String status) {
        controller.attachedText.handleSurfaceStateChanged(
          GalAttachedSurfaceStateEvent(
            target: controller.attachedText.target!,
            state: status == 'ready' ? 'targetReady' : 'suspended',
            status: status,
            providerKind: 2,
            providerId: 3,
            providerStatus: 1,
            shield: const GalAttachedShieldStatus(
              available: true,
              statusFlags: 0x02,
            ),
          ),
        );
      }

      emitShieldState('ready');
      // 屏障：原生点击门由已算好的附着状态推导后才写下（_nativeProviderAdmitted）。
      await _waitUntil(() => nativeInputWrites().contains(true));
      expect(
        controller.attachedText.status,
        GalAttachedTextStatus.activeNative,
      );
      emitShieldState('shieldHandshakePending');
      // 屏障：原生点击门由已算好的附着状态推导后才写下（_nativeProviderAdmitted）。
      await _waitUntil(() => nativeInputWrites().last == false);
      expect(controller.attachedText.status, GalAttachedTextStatus.suspended);
      expect(
        nativeCalls.where(
          (MethodCall call) => call.method == 'attachedConfigure',
        ),
        isEmpty,
      );
    },
  );

  test('查词 route 退役失败不得连坐台词浮窗', () async {
    // 换局时要先退役上一局的查词 route。这里让 runner 明确回 control_rejected
    // ——控制环满时的真实回执，不是「假 runner 不作答」那种 harness 缺口。
    //
    // 这条 native 往返失败**只是查词侧的债**：台词浮窗是另一条独立能力，两者在
    // 同一个 _syncFromSession 里串行只是实现细节。回归的形状是「整局游戏一个字
    // 都不显示，只有 0.5→8s 指数退避在空转」——因为退役的失败分支早退在浮窗
    // updateText/show 之前，`_sessionKey` 永不提交。
    geometryAdmissionOverride = <String, Object?>{'error': 'control_rejected'};
    await controller.start(appModel: await memoryPrefsAppModel());
    await startSession();
    final TexthookerLineEntry first = textService.appendLine(
      '退役失败也要显示的台词',
      source: TexthookerLineSource.websocket,
    )!;

    await _waitUntil(() => controller.displayedLineId == first.id);
    expect(controller.isVisible, isTrue);

    // 只钉实测能杀的两条。「退役未完成不得武装新 route」在本层观察不到（这个
    // fake 里 attached profile 从未同步成功，nativeProviderDesired 恒假，把生产侧
    // 的 `!_lookupRetirementPending` 门删掉本用例也不红），故不写那条空转断言。
    expect(
      nativeCalls
          .where(
            (MethodCall call) => call.method == 'galLookupSetGeometryAdmission',
          )
          .isNotEmpty,
      isTrue,
      reason: '换局必须向 native 发一次退役请求',
    );
  });

  test('first line auto-shows, pause freezes, and resume catches up', () async {
    await controller.start(appModel: await memoryPrefsAppModel());
    await startSession();
    final TexthookerLineEntry first = textService.appendLine(
      '最初の台詞',
      source: TexthookerLineSource.websocket,
    )!;

    await _waitUntil(() => controller.displayedLineId == first.id);
    expect(controller.isVisible, isTrue);
    expect(
      nativeCalls.where((MethodCall call) => call.method == 'show'),
      hasLength(1),
    );
    final MethodCall firstUpdate = nativeCalls.firstWhere(
      (MethodCall call) => call.method == 'updateText',
    );
    expect(
      (firstUpdate.arguments as Map<Object?, Object?>)['lineId'],
      first.id,
    );

    await controller.toggleFollowing();
    final TexthookerLineEntry second = textService.appendLine(
      '暂停期间的新台词',
      source: TexthookerLineSource.websocket,
    )!;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.displayedLineId, first.id);

    await controller.toggleFollowing();
    await _waitUntil(() => controller.displayedLineId == second.id);
    expect(controller.isFollowing, isTrue);
  });

  test(
    'close suppresses one session, manual reopen and next session reset',
    () async {
      await controller.start(appModel: await memoryPrefsAppModel());
      await startSession();
      final TexthookerLineEntry first = textService.appendLine(
        '会话一',
        source: TexthookerLineSource.websocket,
      )!;
      await _waitUntil(() => controller.displayedLineId == first.id);

      await controller.closeForCurrentSession();
      final int showsAfterClose = nativeCalls
          .where((MethodCall call) => call.method == 'show')
          .length;
      textService.appendLine(
        '关闭后不可自动出现',
        source: TexthookerLineSource.websocket,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.isSuppressedForSession, isTrue);
      expect(
        nativeCalls.where((MethodCall call) => call.method == 'show').length,
        showsAfterClose,
      );

      await controller.showManually();
      await _waitUntil(() => controller.isVisible);
      expect(controller.isSuppressedForSession, isFalse);

      await controller.toggleFollowing();
      await controller.togglePassThrough();
      await controller.closeForCurrentSession();
      await session.stopCapture();
      await _waitUntil(() => !controller.isVisible);

      await startSession();
      final TexthookerLineEntry nextSession = textService.appendLine(
        '新会话自动恢复',
        source: TexthookerLineSource.websocket,
      )!;
      await _waitUntil(() => controller.displayedLineId == nextSession.id);
      expect(controller.isFollowing, isTrue);
      expect(controller.isPassThrough, isFalse);
      expect(controller.isSuppressedForSession, isFalse);
    },
  );

  test('全局热键 toggleVisibility：可见时收起并压住本局，再按重新放出（fMicnouU6V）', () async {
    // 未启动（没在 Hook 游戏）时按热键静默无动作，不打任何 native 调用。
    await controller.toggleVisibility();
    expect(nativeCalls, isEmpty);

    await controller.start(appModel: await memoryPrefsAppModel());
    await startSession();
    final TexthookerLineEntry first = textService.appendLine(
      '热键显隐',
      source: TexthookerLineSource.websocket,
    )!;
    await _waitUntil(() => controller.displayedLineId == first.id);
    expect(controller.isVisible, isTrue);

    await controller.toggleVisibility();
    expect(controller.isVisible, isFalse);
    expect(controller.isSuppressedForSession, isTrue);
    expect(nativeShowing, isFalse);
    final int showsAfterHide = nativeCalls
        .where((MethodCall call) => call.method == 'show')
        .length;
    // 收起后新台词不得把浮窗自动弹回来（与浮窗「关闭」按钮同语义）。
    textService.appendLine('收起后不自动出现', source: TexthookerLineSource.websocket);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      nativeCalls.where((MethodCall call) => call.method == 'show').length,
      showsAfterHide,
    );

    await controller.toggleVisibility();
    await _waitUntil(() => controller.isVisible);
    expect(controller.isSuppressedForSession, isFalse);
    expect(nativeShowing, isTrue);
  });

  test('native 推 overlayDestroyed 后镜像被动复位，下一条台词重建窗口', () async {
    await controller.start(appModel: await memoryPrefsAppModel());
    await startSession();
    final TexthookerLineEntry first = textService.appendLine(
      '最初の台詞',
      source: TexthookerLineSource.websocket,
    )!;
    await _waitUntil(() => controller.displayedLineId == first.id);
    final int initialShows = nativeCalls
        .where((MethodCall call) => call.method == 'show')
        .length;

    // HWND 被系统 / 外部 WM_CLOSE 销毁：runner 在 WM_NCDESTROY 里推事件。
    nativeShowing = false;
    await emitFromNative('overlayDestroyed');
    await _waitUntil(() => !controller.isVisible);
    expect(
      controller.isSuppressedForSession,
      isFalse,
      reason:
          '窗口被外部销毁不是用户不想要它 —— 那是 close 的语义，两条事件'
          '不能合并',
    );

    textService.appendLine('次の台詞', source: TexthookerLineSource.websocket);
    // 终态是「重新 show 了、且 Dart 镜像按回包置成可见」：`_visible` 在 show 的回包
    // 之后才写，只等 show 调用会读到还没写的镜像。
    await _waitUntil(
      () =>
          controller.isVisible &&
          nativeCalls.where((MethodCall call) => call.method == 'show').length >
              initialShows,
    );
    expect(controller.isVisible, isTrue);
    expect(nativeShowing, isTrue);
  });

  test('可见性是派生状态：每条台词都不再往 native 打 isShowing 轮询', () async {
    await controller.start(appModel: await memoryPrefsAppModel());
    await startSession();
    final TexthookerLineEntry first = textService.appendLine(
      '一行目',
      source: TexthookerLineSource.websocket,
    )!;
    await _waitUntil(() => controller.displayedLineId == first.id);

    final int probesAfterShow = nativeCalls
        .where((MethodCall call) => call.method == 'isShowing')
        .length;
    for (final String text in <String>['二行目', '三行目', '四行目']) {
      final TexthookerLineEntry line = textService.appendLine(
        text,
        source: TexthookerLineSource.websocket,
      )!;
      await _waitUntil(() => controller.displayedLineId == line.id);
    }

    expect(
      nativeCalls.where((MethodCall call) => call.method == 'isShowing').length,
      probesAfterShow,
      reason:
          '窗口在不在是 native 的事实，它会用 overlayDestroyed 推过来；'
          '按行回头问就是把派生状态退化成轮询',
    );
  });

  test('兜底对账仍在：会话开始时发现窗口已不在就复位镜像', () async {
    await controller.start(appModel: await memoryPrefsAppModel());
    await startSession();
    final TexthookerLineEntry first = textService.appendLine(
      '会话一',
      source: TexthookerLineSource.websocket,
    )!;
    await _waitUntil(() => controller.displayedLineId == first.id);
    expect(controller.isVisible, isTrue);

    // 事件丢了（handler 还没挂上的那段时间窗）：native 已经没窗口，Dart 镜像
    // 还停在 true。开新会话时的一次性对账必须把它拉回来。
    nativeShowing = false;
    await startSession();
    // 屏障：Dart 侧可见镜像只经 isShowing 对账改写，镜像校回时 isShowing 必已发出。
    await _waitUntil(() => !controller.isVisible || nativeShowing);
    expect(
      nativeCalls.where((MethodCall call) => call.method == 'isShowing'),
      isNotEmpty,
      reason: '兜底对账被整个删掉的话，镜像永远校不回来',
    );
  });

  test('selected text thread alone drives the floating line', () async {
    await controller.start(appModel: await memoryPrefsAppModel());
    await startSession();
    expect(await session.selectTextThread(11, threadKey: 'luna:first'), isTrue);
    final TexthookerLineEntry firstThread = textService.appendLine(
      '正确线程',
      source: TexthookerLineSource.engineHook,
      textThreadKey: 'luna:first',
      nativeTextThreadId: 11,
    )!;
    await _waitUntil(() => controller.displayedLineId == firstThread.id);

    final TexthookerLineEntry otherThread = textService.appendLine(
      '另一个线程',
      source: TexthookerLineSource.engineHook,
      textThreadKey: 'luna:second',
      nativeTextThreadId: 22,
    )!;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.displayedLineId, firstThread.id);

    expect(
      await session.selectTextThread(22, threadKey: 'luna:second'),
      isTrue,
    );
    await _waitUntil(() => controller.displayedLineId == otherThread.id);
  });

  test(
    'fresh profile captures selected occurrence from background game',
    () async {
      const String sha =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      const String exe = r'C:\Synthetic\Game.exe';
      const GalLookupReferenceClientV1 client = GalLookupReferenceClientV1(
        widthPx: 1,
        heightPx: 1,
        dpi: 96,
      );
      preferences[GalLookupSurfaceProfileV1.storeKeyForExePath(
        exe,
      )] = jsonEncode(
        const GalLookupSurfaceProfileV1(
          exePath: exe,
          exeSha256: sha,
          mode: GalLookupSurfaceMode.attachedOnly,
          unsafeLeftClickAccepted: true,
          variants: <GalLookupSurfaceVariantV1>[],
        ).toJson(),
      );
      attachedInspectionOverride = <String, Object?>{
        'status': 'targetBackground',
        'exePath': exe,
        'exeSha256': sha,
        'referenceClient': client.toJson(),
      };
      const MethodChannel captureChannel = MethodChannel(
        'app.fushi.reader/window_capture',
      );
      const MethodChannel lookupChannel = MethodChannel(
        'app.fushi.reader/global_lookup',
      );
      final TestDefaultBinaryMessenger messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(lookupChannel, (
        MethodCall call,
      ) async {
        if (call.method == 'isShowing') return false;
        return null;
      });
      messenger.setMockMethodCallHandler(captureChannel, (
        MethodCall call,
      ) async {
        expect(call.method, 'captureWindow');
        expect((call.arguments as Map)['hwnd'], 77);
        expect(nativeShowing, isFalse);
        return <String, Object?>{
          'pngBytes': base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
          ),
          'metadata': const WindowCaptureMetadata(
            capturedHwnd: 77,
            capturedPid: 1234,
            clientLeftPx: 0,
            clientTopPx: 0,
            clientWidthPx: 1,
            clientHeightPx: 1,
            imageWidthPx: 1,
            imageHeightPx: 1,
            dpi: 96,
            clientAreaComplete: true,
            capturedAtTickMs: 100,
          ).toJson(),
        };
      });
      try {
        await controller.start(appModel: await memoryPrefsAppModel());
        await startSession();
        await session.selectTextThread(11, threadKey: 'luna:first');
        final TexthookerLineEntry line = textService.appendLine(
          'Synthetic sample',
          source: TexthookerLineSource.engineHook,
          textThreadKey: 'luna:first',
          nativeTextThreadId: 11,
          sourceSequence: 9,
        )!;
        await _waitUntil(
          () => controller.attachedText.canCaptureCalibrationSample,
        );
        controller.attachedText.handleSurfaceStateChanged(
          GalAttachedSurfaceStateEvent(
            target: controller.attachedText.target!,
            state: 'suspended',
            status: 'targetBackground',
          ),
        );
        final GalLookupCalibrationCapture sample = await controller
            .captureCalibrationSample();
        expect(sample.occurrenceId, line.id);
        expect(sample.sourceSequence, 9);
        expect(sample.selectedThreadKey, 'luna:first');
        expect(sample.sourceText, 'Synthetic sample');
        expect(
          nativeCalls.where(
            (MethodCall call) => call.method == 'attachedSuspendForCapture',
          ),
          isEmpty,
          reason: 'uncalibrated background target has no glyph lease to invent',
        );
      } finally {
        messenger.setMockMethodCallHandler(captureChannel, null);
        messenger.setMockMethodCallHandler(lookupChannel, null);
      }
    },
  );

  test(
    'a current sentence with invalid Magpie mapping is not missing text',
    () async {
      const String exe = r'C:\Synthetic\Game.exe';
      const String sha =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      preferences[GalLookupSurfaceProfileV1.storeKeyForExePath(
        exe,
      )] = jsonEncode(
        const GalLookupSurfaceProfileV1(
          exePath: exe,
          exeSha256: sha,
          mode: GalLookupSurfaceMode.attachedOnly,
          unsafeLeftClickAccepted: true,
          variants: <GalLookupSurfaceVariantV1>[],
        ).toJson(),
      );
      attachedInspectionOverride = <String, Object?>{
        'status': 'targetBackground',
        'exePath': exe,
        'exeSha256': sha,
        'referenceClient': const GalLookupReferenceClientV1(
          widthPx: 1280,
          heightPx: 720,
          dpi: 96,
        ).toJson(),
      };
      await controller.start(appModel: await memoryPrefsAppModel());
      await startSession();
      await session.selectTextThread(11, threadKey: 'luna:first');
      textService.appendLine(
        '合成本文',
        source: TexthookerLineSource.engineHook,
        textThreadKey: 'luna:first',
        nativeTextThreadId: 11,
        sourceSequence: 9,
      );
      await _waitUntil(
        () => controller.attachedText.canCaptureCalibrationSample,
      );
      controller.attachedText.handleSurfaceStateChanged(
        GalAttachedSurfaceStateEvent(
          target: controller.attachedText.target!,
          state: 'suspended',
          status: 'targetMappingUnavailable',
          reason: 'magpie_source_viewport_invalid',
        ),
      );
      await expectLater(
        controller.captureCalibrationSample(),
        throwsA(
          isA<GalLookupCalibrationCaptureException>()
              .having(
                (e) => e.failure,
                'failure',
                GalLookupCalibrationCaptureFailure.surfaceMappingUnavailable,
              )
              .having(
                (e) => e.captureReason,
                'reason',
                'magpie_source_viewport_invalid',
              ),
        ),
      );
    },
  );

  test(
    'saved rectangle is restored and changed bounds are persisted',
    () async {
      preferences['gal_hook_text_window_rect'] =
          '{"left":12,"top":34,"width":800,"height":180}';
      await controller.start(appModel: await memoryPrefsAppModel());
      await startSession();
      textService.appendLine('位置を復元する', source: TexthookerLineSource.websocket);
      // 屏障：isVisible 只由 show 的回包置位，可见时 show 必已发出。
      await _waitUntil(() => controller.isVisible);

      final MethodCall show = nativeCalls.lastWhere(
        (MethodCall call) => call.method == 'show',
      );
      final Map<Object?, Object?> args =
          show.arguments as Map<Object?, Object?>;
      expect(args['left'], 12);
      expect(args['top'], 34);
      expect(args['width'], 800);
      expect(args['height'], 180);

      const MethodCodec codec = StandardMethodCodec();
      final ByteData data = codec.encodeMethodCall(
        const MethodCall('windowRectChanged', <String, Object?>{
          'left': 50,
          'top': 60,
          'width': 950,
          'height': 200,
        }),
      );
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            'app.fushi.reader/gal_hook_text',
            data,
            (_) {},
          );
      await _waitUntil(
        () =>
            (preferences['gal_hook_text_window_rect'] as String?)?.contains(
              '"left":50',
            ) ==
            true,
      );
    },
  );

  // BUG-1095：字号是一条独立偏好，与窗口几何（gal_hook_text_window_rect）互不影响。
  // 修复前 native 按窗口高度缩放字号，「拖高浮窗」＝「放大台词」，可见行数几乎不涨。
  test('保存的字号随 show 一起送给 native，且窗口几何不受影响', () async {
    preferences['gal_hook_text_font_size'] = 48.0;
    preferences['gal_hook_text_window_rect'] =
        '{"left":12,"top":34,"width":800,"height":180}';
    await controller.start(appModel: await memoryPrefsAppModel());
    await startSession();
    textService.appendLine('フォントサイズ', source: TexthookerLineSource.websocket);
    // 屏障：isVisible 只由 show 的回包置位，可见时 show 必已发出。
    await _waitUntil(() => controller.isVisible);

    final MethodCall show = nativeCalls.lastWhere(
      (MethodCall call) => call.method == 'show',
    );
    final Map<Object?, Object?> args = show.arguments as Map<Object?, Object?>;
    expect(args['fontSize'], 48.0, reason: '字号必须来自偏好，而不是硬常量');
    expect(controller.fontSize, 48.0);
    expect(args['height'], 180, reason: '改字号不得连带改窗口几何（两者已解耦）');
  });

  test('越界的历史脏字号被收敛到合法区间', () async {
    preferences['gal_hook_text_font_size'] = 9999.0;
    await controller.start(appModel: await memoryPrefsAppModel());
    expect(controller.fontSize, PreferencesRepository.galHookTextFontSizeMax);
  });

  test('show 携带完整外观偏好，背景颜色与透明度正确合成', () async {
    preferences.addAll(<String, Object?>{
      'gal_hook_text_letter_spacing': 2.0,
      'gal_hook_text_line_height': 1.35,
      'gal_hook_text_continuation_indent': 1.0,
      'gal_hook_text_bold': false,
      'gal_hook_text_alignment': 'left',
      'gal_hook_text_direction': 'vertical-rl',
      'gal_hook_text_color': 0xFF102030,
      'gal_hook_text_background_color': 0xFF405060,
      'gal_hook_text_window_bg_opacity': 0.5,
      'gal_hook_text_outline_color': 0xAA010203,
      'gal_hook_text_outline_width': 2.25,
      'gal_hook_text_padding': 28.0,
      'gal_hook_text_corner_radius': 16.0,
    });
    await controller.start(appModel: await memoryPrefsAppModel());
    await startSession();
    textService.appendLine('外観設定', source: TexthookerLineSource.websocket);
    // 屏障：isVisible 只由 show 的回包置位，可见时 show 必已发出。
    await _waitUntil(() => controller.isVisible);

    final MethodCall show = nativeCalls.lastWhere(
      (MethodCall call) => call.method == 'show',
    );
    final Map<Object?, Object?> args = show.arguments as Map<Object?, Object?>;
    expect(args['letterSpacing'], 2.0);
    expect(args['lineHeight'], 1.35);
    expect(args['continuationIndent'], 1.0);
    expect(args['bold'], isFalse);
    expect(args['textAlignment'], 1);
    expect(args['verticalText'], isTrue);
    expect(args['textColor'], 0xFF102030);
    expect(args['bgColor'], 0x80405060);
    expect(args['outlineColor'], 0xAA010203);
    expect(args['outlineWidth'], 2.25);
    expect(args['textPadding'], 28.0);
    expect(args['cornerRadius'], 16.0);
  });

  test('applyAppearanceFromPreferences 立即把整支样式推给 native', () async {
    await controller.start(appModel: await memoryPrefsAppModel());
    preferences.addAll(<String, Object?>{
      'gal_hook_text_color': 0xFFABCDEF,
      'gal_hook_text_letter_spacing': 3.5,
      'gal_hook_text_outline_width': 0.0,
      // 越界的脏值收敛到合法区间再下发。
      'gal_hook_text_continuation_indent': -99.0,
    });

    await controller.applyAppearanceFromPreferences();

    final MethodCall style = nativeCalls.lastWhere(
      (MethodCall call) => call.method == 'updateStyle',
    );
    final Map<Object?, Object?> args = style.arguments as Map<Object?, Object?>;
    expect(args['textColor'], 0xFFABCDEF);
    expect(args['letterSpacing'], 3.5);
    expect(args['outlineWidth'], 0.0);
    expect(
      args['continuationIndent'],
      PreferencesRepository.galHookTextContinuationIndentMin,
    );
  });

  test('文字方向默认横排；改成竖排 / 改回来都立即推给 native，非法值当横排', () async {
    await controller.start(appModel: await memoryPrefsAppModel());
    Future<Object?> pushed() async {
      await controller.applyAppearanceFromPreferences();
      return (nativeCalls
              .lastWhere((MethodCall call) => call.method == 'updateStyle')
              .arguments
          as Map<Object?, Object?>)['verticalText'];
    }

    expect(await pushed(), isFalse);
    preferences['gal_hook_text_direction'] = 'vertical-rl';
    expect(await pushed(), isTrue);
    preferences['gal_hook_text_direction'] = 'vertical-lr';
    expect(await pushed(), isFalse);
    preferences['gal_hook_text_direction'] = 'horizontal';
    expect(await pushed(), isFalse);
  });

  test('applyFontSizeFromPreferences 立刻把新字号经 updateStyle 推给 native', () async {
    await controller.start(appModel: await memoryPrefsAppModel());
    await startSession();
    textService.appendLine('設定から変更', source: TexthookerLineSource.websocket);
    await _waitUntil(() => controller.isVisible);
    expect(controller.fontSize, kGalHookTextFontSize);

    // 设置页写 pref（真实链路是 AppModel.setGalHookTextFontSize）后调用本方法。
    preferences['gal_hook_text_font_size'] = 20.0;
    await controller.applyFontSizeFromPreferences();

    expect(controller.fontSize, 20.0);
    final MethodCall style = nativeCalls.lastWhere(
      (MethodCall call) => call.method == 'updateStyle',
    );
    expect(
      (style.arguments as Map<Object?, Object?>)['fontSize'],
      20.0,
      reason: '漏掉这一步字号只落了盘，浮窗要等下次改透明度才顺带刷新（TODO-1069 同款纪律）',
    );

    // 幂等：值没变时不再重复推 native。
    final int stylePushes = nativeCalls
        .where((MethodCall c) => c.method == 'updateStyle')
        .length;
    await controller.applyFontSizeFromPreferences();
    expect(
      nativeCalls.where((MethodCall c) => c.method == 'updateStyle').length,
      stylePushes,
    );
  });
}
