// Issue #6309 — 关闭早于显示 / 渲染失败 / 无卡片时窗口保持隐藏 / 固定与嵌套查词回归。
//
// 驱动真实的 GlobalLookupController 单例与 Mock MethodChannel，覆盖：
//  1. 触发查词后、overlaySize 到达前收到 overlayHidden（先关闭）：晚到的
//     overlaySize 不再发送 reveal/revealStack，onRevealed 不触发。
//  2. 调用 dismissDesktopLookup() 后、overlayHidden 尚未回传的空窗期：晚到的
//     overlaySize 立即被拦掉（不发 revealStack），随后 overlayHidden 到达时
//     onHidden 仍照常触发一次。
//  3. 触发桌面查词后，宿主回报 root 渲染失败（overlayRenderFailed）：取消兜底
//     定时器、收起窗口（hide notify:false）、结束路由，不再发 reveal/revealStack。
//  4. 嵌套子卡渲染失败（overlayRenderFailed, isRoot=false）：只裁掉失败子卡并
//     保留根卡（retainStack），不关掉整个查词窗。
//  5. 桌面查词始终没收到 overlaySize（如静默渲染失败）：ready-safety 到上限后
//     收起窗口（hide notify:false）并中止路由，绝不调用 reveal() 显示空白窗口。
//  6. 正常嵌套查词与正常 overlaySize 仍正常发送 revealStack 并触发 onRevealed。
//  7. 触发查词时（desktop）在抓词/搜索前请求原生 armPendingDismiss，覆盖
//     0~150ms 的点击外部窗口。

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/lookup/popup_dictionary_entry.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_dictionary_lookup.dart';
import '../helpers/fixed_popup_dictionary_entry.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

class _RaceAppModel extends AppModel {
  _RaceAppModel()
    : super(testPlatformServices(isWindows: true, isDesktop: true)) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _RaceAppModelTheme();
  }

  @override
  PopupDictionaryEntry createPopupDictionaryEntry() =>
      FixedPopupDictionaryEntry(this);

  @override
  LookupSize get overlayLookupEffectiveSize => const LookupSize(420.0, 600.0);

  @override
  List<String> get enabledAudioSources => const <String>[];

  @override
  List<AudioSourceConfig> get audioSourceConfigs => const <AudioSourceConfig>[];

  @override
  DictionaryLookupService get dictionaryLookup => _fakeLookupService;
  late final DictionaryLookupService _fakeLookupService = FakeDictionaryLookup(
    this,
    _fakeLookup,
  );

  Completer<void>? holdLookup;

  Future<DictionarySearchResult> _fakeLookup(
    LookupQuery query, {
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) async {
    final Completer<void>? hold = holdLookup;
    if (hold != null) await hold.future;
    return DictionarySearchResult(
      searchTerm: query.rawTerm,
      entries: <DictionaryEntry>[DictionaryEntry(word: query.rawTerm)],
      bestLength: query.rawTerm.length,
    );
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _RaceAppModelPrefs
            ? prefsRepo
            : _RaceAppModelPrefs(prefsRepo),
      );
}

class _RaceAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

class _RaceAppModelPrefs extends PreferencesRepository {
  _RaceAppModelPrefs(super.base) : super.sharing();

  @override
  int get maximumTerms => 10;

  @override
  bool get appExternalHotkeysEnabled => true;

  @override
  double get dictionaryFontSize => 16.0;

  @override
  double get popupWheelSpeed => 1.0;

  @override
  bool get popupInstantScroll => false;

  @override
  double get popupInstantScrollWheelStep => 0.5;

  @override
  double get popupInstantScrollTouchStep => 0.5;

  @override
  bool get deduplicatePitchAccents => false;

  @override
  bool get harmonicFrequency => false;

  @override
  bool get showExpressionTags => false;

  @override
  bool get popupNavButtons => true;

  @override
  bool get collapseDictionaries => false;

  @override
  bool get compactGlossaries => false;

  @override
  bool get dictionaryUnifiedStyle => true;

  @override
  bool get lookupBlockCapture => false;

  @override
  Map<String, String> get customDictCSS => const <String, String>{};

  @override
  String get globalDictCSS => '';
}

({String source, int routeEpoch, int lookupEpoch}) _routeFromRender(
  String json,
) {
  const String marker = 'beginLookup("global-lookup-root", ';
  final int at = json.indexOf(marker);
  expect(at, greaterThanOrEqualTo(0));
  final int start = at + marker.length;
  final int end = json.indexOf('}', start);
  expect(end, greaterThan(start));
  final Map<String, Object?> route = Map<String, Object?>.from(
    jsonDecode(json.substring(start, end + 1)) as Map,
  );
  return (
    source: route['source'] as String,
    routeEpoch: (route['routeEpoch'] as num).toInt(),
    lookupEpoch: (route['lookupEpoch'] as num).toInt(),
  );
}

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel channel = FushiChannels.globalLookup;
  const StandardMethodCodec codec = StandardMethodCodec();
  final _RaceAppModel appModel = _RaceAppModel();

  setUpAll(() async {
    final FushiDatabase db = await openLoadedMemoryDb();
    appModel.wireDatabaseForTesting(db);
    await wireMemoryPrefs(appModel, db: db);
    await appModel.dictRepo.loadFromDb();
    wireTempAppDirectory(appModel);
  });
  declareMemoryMediaSourceDb();

  late List<MethodCall> calls;
  late int revealedCount;
  late int hiddenCount;

  Future<GlobalLookupController> startOverlay(WidgetTester tester) async {
    calls = <MethodCall>[];
    revealedCount = 0;
    hiddenCount = 0;
    appModel.holdLookup = null;
    GlobalLookupController.platformOverride = true;
    final GlobalLookupController controller = GlobalLookupController.instance;
    controller.onRevealed = (_, _) => revealedCount++;
    controller.onHidden = () => hiddenCount++;
    addTearDown(() {
      controller.onRevealed = null;
      controller.onHidden = null;
      GlobalLookupController.platformOverride = null;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      MethodCall call,
    ) async {
      calls.add(call);
      if (call.method == 'showAt') {
        return <String, Object?>{
          'ok': true,
          'workW': 2560.0,
          'workH': 1400.0,
          'cursorWorkX': 400,
          'cursorWorkY': 300,
          'monitorDpr': 1.0,
        };
      }
      if (call.method == 'isWebViewReady') return true;
      if (call.method == 'isShowing') return false;
      return null;
    });
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: appModel.navigatorKey,
        home: const SizedBox.shrink(),
      ),
    );
    await tester.pump();
    await tester.runAsync<void>(() => controller.start(appModel: appModel));
    await tester.pump();
    return controller;
  }

  Future<void> sendOverlayHidden(
    ({String source, int routeEpoch, int lookupEpoch}) route,
  ) async {
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        MethodCall('overlayHidden', <String, Object?>{
          'source': route.source,
          'routeEpoch': route.routeEpoch,
          'lookupEpoch': route.lookupEpoch,
        }),
      ),
      (_) {},
    );
  }

  Future<void> sendJsMessage(
    ({String source, int routeEpoch, int lookupEpoch}) route,
    Map<String, Object?> message, {
    String frameId = 'global-lookup-root',
  }) async {
    final Map<String, Object?> stamped = <String, Object?>{
      ...message,
      '__frameId': frameId,
      '__source': route.source,
      '__routeEpoch': route.routeEpoch,
      '__lookupEpoch': route.lookupEpoch,
    };
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        MethodCall('jsMessage', <String, Object?>{
          'payload': jsonEncode(stamped),
        }),
      ),
      (_) {},
    );
  }

  Future<void> sendOverlaySize(
    ({String source, int routeEpoch, int lookupEpoch}) route, {
    int geometryEpoch = 1,
    double width = 360,
    double height = 240,
  }) => sendJsMessage(route, <String, Object?>{
    'handler': 'overlaySize',
    'args': <Object?>[
      1.0,
      <String, Object?>{
        'left': 0.0,
        'top': 0.0,
        'width': width,
        'height': height,
        'rootHeight': height,
        'geometryEpoch': geometryEpoch,
      },
    ],
  });

  List<MethodCall> reveals() => calls
      .where(
        (MethodCall c) => c.method == 'reveal' || c.method == 'revealStack',
      )
      .toList();

  List<String> renderStacks() => calls
      .where((MethodCall c) => c.method == 'render')
      .map((MethodCall c) => (c.arguments as Map)['json'] as String)
      .where((String json) => json.contains('renderStack('))
      .toList();

  String lastRetainScript() => calls
      .where((MethodCall c) => c.method == 'render')
      .map((MethodCall c) => (c.arguments as Map)['json'] as String)
      .lastWhere((String json) => json.contains('retainStack('));

  testWidgets('先收到 overlayHidden、后到达 overlaySize 时不再显示卡片', (
    WidgetTester tester,
  ) async {
    final GlobalLookupController controller = await startOverlay(tester);
    calls.clear();
    expect(await controller.lookupText('猫'), isTrue);
    final ({String source, int routeEpoch, int lookupEpoch}) route =
        _routeFromRender(renderStacks().single);

    await sendOverlayHidden(route);
    expect(hiddenCount, 1);
    expect(controller.desktopLookupInFlight, isFalse);

    await sendOverlaySize(route, geometryEpoch: 1);
    await tester.pump(const Duration(seconds: 4));

    expect(reveals(), isEmpty, reason: '关闭后到达的 overlaySize 不得再触发显示');
    expect(revealedCount, 0);
  });

  testWidgets('dismissDesktopLookup 发出后、overlayHidden 回传前到达的 overlaySize 被拦掉', (
    WidgetTester tester,
  ) async {
    final GlobalLookupController controller = await startOverlay(tester);
    calls.clear();
    expect(await controller.lookupText('犬'), isTrue);
    final ({String source, int routeEpoch, int lookupEpoch}) route =
        _routeFromRender(renderStacks().single);

    controller.dismissDesktopLookup();
    expect(
      calls.any((MethodCall c) => c.method == 'hide'),
      isTrue,
      reason: 'dismissDesktopLookup 必须向原生发送 hide',
    );

    // 关闭请求已发出、overlayHidden 还未回传：晚到的显示回调必须被拦截。
    await sendOverlaySize(route, geometryEpoch: 1);
    await tester.pump(const Duration(seconds: 4));
    expect(reveals(), isEmpty, reason: '关闭中的路由绝不能再被晚到的 overlaySize 显示');
    expect(revealedCount, 0);

    // 原生回传 overlayHidden 后仍正常触发一次 onHidden。
    await sendOverlayHidden(route);
    expect(hiddenCount, 1);
    expect(controller.desktopLookupInFlight, isFalse);
  });

  testWidgets('根卡渲染失败（overlayRenderFailed）立即收起窗口且不再显示', (
    WidgetTester tester,
  ) async {
    final GlobalLookupController controller = await startOverlay(tester);
    calls.clear();
    expect(await controller.lookupText('鳥'), isTrue);
    final ({String source, int routeEpoch, int lookupEpoch}) route =
        _routeFromRender(renderStacks().single);
    final int hidesBeforeFailure = calls
        .where((MethodCall c) => c.method == 'hide')
        .length;

    await sendJsMessage(route, <String, Object?>{
      'handler': 'overlayRenderFailed',
      'args': <Object?>['global-lookup-root', true, 'eval boom'],
    });
    await tester.pump(const Duration(seconds: 4));

    final List<MethodCall> hidesAfterFailure = calls
        .where((MethodCall c) => c.method == 'hide')
        .skip(hidesBeforeFailure)
        .toList();
    expect(hidesAfterFailure, isNotEmpty, reason: '根卡渲染失败必须收起原生窗口');
    expect(
      (hidesAfterFailure.first.arguments as Map)['notify'],
      isFalse,
      reason: '失败回滚不属于用户关闭',
    );
    expect(reveals(), isEmpty, reason: '渲染失败后不得再 reveal');
    expect(revealedCount, 0);
    expect(controller.desktopLookupInFlight, isFalse);
  });

  testWidgets('嵌套子卡渲染失败只裁掉失败子卡，根卡保持可见', (WidgetTester tester) async {
    final GlobalLookupController controller = await startOverlay(tester);
    calls.clear();
    expect(await controller.lookupText('花'), isTrue);
    final ({String source, int routeEpoch, int lookupEpoch}) route =
        _routeFromRender(renderStacks().single);

    await sendOverlaySize(route, geometryEpoch: 1);
    expect(reveals().length, 1);
    expect(revealedCount, 1);

    // 触发嵌套查词推入子卡。
    await sendJsMessage(route, <String, Object?>{
      'handler': 'onLinkClick',
      'args': <Object?>[
        '桜',
        <String, Object?>{'x': 10.0, 'y': 20.0, 'width': 30.0, 'height': 18.0},
      ],
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    final String nestedScript = renderStacks().last;
    final Match? childMatch = RegExp(
      r'"id":"(frame-\d+)"',
    ).firstMatch(nestedScript);
    expect(childMatch, isNotNull, reason: '嵌套查词应推入子卡');
    final String childId = childMatch!.group(1)!;
    final int hidesBefore = calls
        .where((MethodCall c) => c.method == 'hide')
        .length;

    await sendJsMessage(route, <String, Object?>{
      'handler': 'overlayRenderFailed',
      'args': <Object?>[childId, false, 'child eval boom'],
    }, frameId: childId);
    await tester.pump();

    expect(
      calls.where((MethodCall c) => c.method == 'hide').length,
      hidesBefore,
      reason: '子卡渲染失败不得关闭健康的根卡窗口',
    );
    expect(lastRetainScript(), contains('retainStack(["global-lookup-root"])'));
    expect(controller.desktopLookupInFlight, isTrue);

    await sendOverlayHidden(route);
  });

  testWidgets('桌面查词无 overlaySize 时 ready-safety 到上限只隐藏不显示空白窗', (
    WidgetTester tester,
  ) async {
    final GlobalLookupController controller = await startOverlay(tester);
    calls.clear();
    expect(await controller.lookupText('空'), isTrue);
    final int hidesBefore = calls
        .where((MethodCall c) => c.method == 'hide')
        .length;

    // 连续推进超过 7 * 450ms：即便 isWebViewReady()==true，无卡片几何也不得 reveal。
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }

    expect(reveals(), isEmpty, reason: '无卡片几何时不得调用 reveal 显示透明挡点击窗口');
    expect(revealedCount, 0);
    expect(
      calls.where((MethodCall c) => c.method == 'hide').length,
      greaterThan(hidesBefore),
      reason: '超时未渲染必须收起窗口',
    );
    expect(controller.desktopLookupInFlight, isFalse);
  });

  testWidgets('桌面查词在抓词/搜索前请求原生 armPendingDismiss，覆盖 0~150ms 点击外部', (
    WidgetTester tester,
  ) async {
    final GlobalLookupController controller = await startOverlay(tester);
    calls.clear();
    final Completer<void> hold = Completer<void>();
    appModel.holdLookup = hold;

    final Future<bool> pending = controller.lookupText('光');
    await tester.pump();

    expect(
      calls.any((MethodCall c) => c.method == 'armPendingDismiss'),
      isTrue,
      reason: '桌面查词在等待结果期间必须开启 pending 点击外部监听',
    );

    // 模拟在 0~150ms 搜索尚未完成时用户点击外部，原生回报 overlayHidden。
    final MethodCall armCall = calls.firstWhere(
      (MethodCall c) => c.method == 'armPendingDismiss',
    );
    final Map<Object?, Object?> armArgs =
        armCall.arguments as Map<Object?, Object?>;
    await sendOverlayHidden((
      source: armArgs['source'] as String,
      routeEpoch: (armArgs['routeEpoch'] as num).toInt(),
      lookupEpoch: (armArgs['lookupEpoch'] as num).toInt(),
    ));

    hold.complete();
    final bool shown = await pending;
    await tester.pump(const Duration(seconds: 4));

    expect(shown, isFalse, reason: '搜索完成前已关闭，本次查词必须中止');
    expect(
      calls.where((MethodCall c) => c.method == 'showAt'),
      isEmpty,
      reason: '已关闭的查词不得再 showAt',
    );
    expect(reveals(), isEmpty);
    expect(revealedCount, 0);
    expect(hiddenCount, 1);
  });
}
