// 样式方案接进台词窗控制器（拍板台 OX0GaMWn7M）：游戏的身份一确定就换成它绑的方案，
// 换上的样式随 show 送给 native；游戏在跑时启用 / 新建方案会把这个游戏绑上去并立刻
// 重推样式。附着路径的 exe 是会话开始后才反查出来的，这里走的就是附着路径。
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/gal_hook_text_overlay_controller.dart';
import 'package:fushi/src/lookup/gal_hook_text_style_presets.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/galgame_audio_encode.dart';
import 'package:fushi/src/mining/galgame_audio_source.dart';
import 'package:fushi/src/mining/galgame_japanese_locale.dart';
import 'package:fushi/src/mining/window_capture_channel.dart';
import 'package:fushi/src/platform/gal_hook_text_overlay_channel.dart';
import 'package:fushi/src/sync/texthooker_service.dart';

import '../helpers/memory_prefs.dart';
import '../helpers/real_until.dart';

class _TestEngine extends EngineHookGalAudioSource {
  _TestEngine()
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

/// 当前样式就是控制器读的那张偏好表（样式 JSON 的字段名就是偏好键名）。
class _PrefsMapStyleStore implements GalHookTextStyleStore {
  _PrefsMapStyleStore(this._preferences);

  final Map<String, Object?> _preferences;
  String bookJson = '';

  @override
  GalHookTextStyle readLive() => GalHookTextStyle.fromJson(_preferences);

  @override
  Future<void> writeLive(GalHookTextStyle style) async =>
      _preferences.addAll(style.toJson());

  @override
  String readBook() => bookJson;

  @override
  Future<void> writeBook(String encoded) async => bookJson = encoded;
}

GalHookTextStyle _sized(double size) => GalHookTextStyle.fromJson(
  <String, Object?>{'gal_hook_text_font_size': size},
);

const String _exeA = r'C:\Games\A\a.exe';
const String _exeB = r'C:\Games\B\b.exe';
const String _keyA = r'c:\games\a\a.exe';
const String _keyB = r'c:\games\b\b.exe';

void main() {
  declareMemoryMediaSourceDb();
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('app.fushi.reader/gal_hook_text');
  late List<MethodCall> nativeCalls;
  late TexthookerService textService;
  late GalHookSessionController session;
  late GalHookTextOverlayController controller;
  late Map<String, Object?> preferences;
  late _PrefsMapStyleStore store;
  late int lookupRequestSeq;

  setUp(() {
    nativeCalls = <MethodCall>[];
    preferences = <String, Object?>{};
    store = _PrefsMapStyleStore(preferences);
    lookupRequestSeq = 0;
    bool nativeShowing = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          nativeCalls.add(call);
          if (call.method == 'show') {
            nativeShowing = true;
            return true;
          }
          if (call.method == 'hide') nativeShowing = false;
          if (call.method == 'isShowing') return nativeShowing;
          if (call.method.startsWith('galLookup')) {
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
      // 附着路径由 PID 反查 exe：pid 1 = 游戏 A，pid 2 = 游戏 B，其余查不到。
      targetImagePathProbe: (int pid) => switch (pid) {
        1 => _exeA,
        2 => _exeB,
        _ => null,
      },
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
          }) => _TestEngine(),
      endpointStatusLoader: () => const [],
    );
    controller = GalHookTextOverlayController.test(
      session: session,
      preferenceReader: (String key, {required Object? defaultValue}) =>
          preferences[key] ?? defaultValue,
      preferenceWriter: (String key, Object? value) async {
        preferences[key] = value;
      },
      styleStore: store,
    );
  });

  tearDown(() async {
    await controller.stopForTesting();
    await session.close();
    GalHookTextOverlayChannel.platformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> attach(int pid) => session.startAttachedCapture(
    ExternalWindowInfo(hwnd: 70 + pid, pid: pid, title: 'Game $pid'),
  );

  Map<Object?, Object?> lastArgs(String method) =>
      nativeCalls
              .lastWhere((MethodCall call) => call.method == method)
              .arguments
          as Map<Object?, Object?>;

  test('游戏启动：换成它绑的方案，换上的字号随 show 送给 native', () async {
    preferences['gal_hook_text_font_size'] = 30.0;
    store.bookJson = GalHookTextStylePresetBook(
      presets: <GalHookTextStylePreset>[
        GalHookTextStylePreset(id: 'p1', name: 'A', style: _sized(44)),
      ],
      games: const <String, String>{_keyA: 'p1'},
    ).encode();

    await controller.start(appModel: await memoryPrefsAppModel());
    await attach(1);
    textService.appendLine('一行目', source: TexthookerLineSource.websocket);
    // 屏障：isVisible 就是 native `show` 的返回值（`_visible = await …show(…)`），它变真时
    // show 已带着字号发出；这局游戏的方案在 show 之前已 await 换上（含偏好回写）。
    await untilReal(() => controller.isVisible, what: 'overlay did not show');

    expect(lastArgs('show')['fontSize'], 44.0);
    expect(controller.fontSize, 44.0);
    expect(controller.stylePresetGameKey, _keyA);
    expect(controller.stylePresetBook.activeId, 'p1');
    expect(preferences['gal_hook_text_font_size'], 44.0);
  });

  test('没绑方案的游戏：样式原样，使用中的方案被放下（改动不记到别的游戏头上）', () async {
    preferences['gal_hook_text_font_size'] = 36.0;
    store.bookJson = GalHookTextStylePresetBook(
      presets: <GalHookTextStylePreset>[
        GalHookTextStylePreset(id: 'p1', name: 'A', style: _sized(44)),
      ],
      activeId: 'p1',
      games: const <String, String>{_keyA: 'p1'},
    ).encode();

    await controller.start(appModel: await memoryPrefsAppModel());
    await attach(2);
    textService.appendLine('一行目', source: TexthookerLineSource.websocket);
    // 屏障：isVisible 就是 native `show` 的返回值（`_visible = await …show(…)`），它变真时
    // show 已带着字号发出；这局游戏的方案在 show 之前已 await 换上（含偏好回写）。
    await untilReal(() => controller.isVisible, what: 'overlay did not show');

    expect(lastArgs('show')['fontSize'], 36.0);
    final GalHookTextStylePresetBook book = controller.stylePresetBook;
    expect(book.activeId, isNull);
    expect(book.byId('p1')!.style, _sized(36), reason: '离开 A 时存下当时的样式');
    expect(book.games, const <String, String>{_keyA: 'p1'});
  });

  test('游戏在跑时启用 / 新建方案：绑到这个游戏，样式立刻重推', () async {
    preferences['gal_hook_text_font_size'] = 30.0;
    store.bookJson = GalHookTextStylePresetBook(
      presets: <GalHookTextStylePreset>[
        GalHookTextStylePreset(
          id: 'p1',
          name: '大字',
          style: GalHookTextStyle.fromJson(const <String, Object?>{
            'gal_hook_text_font_size': 60.0,
            'gal_hook_text_idle_mode': 2,
          }),
        ),
      ],
    ).encode();

    await controller.start(appModel: await memoryPrefsAppModel());
    await attach(2);
    textService.appendLine('一行目', source: TexthookerLineSource.websocket);
    // 屏障：isVisible 就是 native `show` 的返回值（`_visible = await …show(…)`），它变真时
    // show 已带着字号发出；这局游戏的方案在 show 之前已 await 换上（含偏好回写）。
    await untilReal(() => controller.isVisible, what: 'overlay did not show');
    expect(lastArgs('show')['fontSize'], 30.0);

    await controller.activateStylePreset('p1');
    expect(lastArgs('updateStyle')['fontSize'], 60.0);
    // 「平时收起台词」不在 updateStyle 里，另推一条；漏推要到下次 show 才跟上。
    expect(lastArgs('setCaptionIdle')['captionIdleMode'], 2);
    expect(controller.stylePresetBook.games, const <String, String>{
      _keyB: 'p1',
    });

    // 用着「大字」把字号调到 50（设置页的写法：写偏好 → 重读重推），存成新方案。
    preferences['gal_hook_text_font_size'] = 50.0;
    await controller.applyAppearanceFromPreferences();
    await controller.saveStylePreset('方案 2');
    final GalHookTextStylePresetBook book = controller.stylePresetBook;
    expect(book.activeId, 'p2');
    expect(book.byId('p2')!.name, '方案 2');
    expect(book.games, const <String, String>{_keyB: 'p2'});

    // 不使用方案：当前游戏解绑，样式不变。
    await controller.releaseStylePreset();
    expect(controller.stylePresetBook.activeId, isNull);
    expect(controller.stylePresetBook.games, isEmpty);
    expect(controller.fontSize, 50.0);
  });
}
