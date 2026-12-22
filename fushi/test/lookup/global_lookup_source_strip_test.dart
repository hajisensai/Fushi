// 拍板 design-clipboard-overlay-whole：整段文字（剪贴板 / 托盘 / 选区）在应用外覆盖窗里
// 走整句路径——根卡顶部源文本条显示全文，点条上的字在同一张卡里原地重查（不重新
// showAt、不抢前台）。这里从控制器的公开入口一路驱动到平台通道，断言真正发给宿主的
// renderStack 负载与宿主回送的点字消息。
import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/lookup/global_lookup_render.dart' show OverlayNotice;
import 'package:fushi/src/lookup/selection_capture_ffi.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import 'package:fushi/src/lookup/popup_dictionary_entry.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/fake_dictionary_lookup.dart';
import '../helpers/fixed_popup_dictionary_entry.dart';

const List<String> _kWords = <String>['猫', '好き'];

class _LookupAppModel extends AppModel {
  _LookupAppModel()
    : super(testPlatformServices(isWindows: true, isDesktop: true)) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _LookupAppModelTheme();
  }

  @override
  PopupDictionaryEntry createPopupDictionaryEntry() =>
      FixedPopupDictionaryEntry(this);

  @override
  LookupSize get overlayLookupEffectiveSize => const LookupSize(420.0, 600.0);

  @override
  List<String> get enabledAudioSources => const <String>[];

  // 整段文字查词照常自动朗读首条（clipboard 路径不关 autoRead）：测试里没有本地
  // 音频库，音源配置给空表，朗读走「无音源」分支。
  @override
  List<AudioSourceConfig> get audioSourceConfigs => const <AudioSourceConfig>[];

  @override
  DictionaryLookupService get dictionaryLookup => _fakeLookupService;
  late final DictionaryLookupService _fakeLookupService = FakeDictionaryLookup(
    this,
    fakeLookup,
  );

  /// 每次交给引擎的查询串（按顺序）。
  final List<String> searchedTerms = <String>[];

  /// 按查询串扣住结果：在场的 Completer 完成前该查询不返回（模拟慢查询晚到）。
  final Map<String, Completer<void>> holds = <String, Completer<void>>{};

  /// 假词典：查询串以 [_kWords] 里的某个词开头就命中它（bestLength = 词长），否则
  /// 零命中。足以让源文本条的高亮跨度可断言。
  Future<DictionarySearchResult> fakeLookup(
    LookupQuery query, {
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) async {
    searchedTerms.add(query.rawTerm);
    final Completer<void>? hold = holds[query.rawTerm];
    if (hold != null) await hold.future;
    for (final String word in _kWords) {
      if (query.rawTerm.startsWith(word)) {
        return DictionarySearchResult(
          searchTerm: query.rawTerm,
          entries: <DictionaryEntry>[DictionaryEntry(word: word)],
          bestLength: word.length,
        );
      }
    }
    return DictionarySearchResult(searchTerm: query.rawTerm);
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _LookupAppModelPrefs
            ? prefsRepo
            : _LookupAppModelPrefs(prefsRepo),
      );
}

/// [_LookupAppModel] 覆写的 [ThemeNotifier] 成员。
class _LookupAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

/// [_LookupAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _LookupAppModelPrefs extends PreferencesRepository {
  _LookupAppModelPrefs(super.base) : super.sharing();

  @override
  int get maximumTerms => 10;

  // 偏好仓库是一份空的内存库（setUpAll 里接），controller.start 读到的显示类偏好在这里
  // 钉值；应用外快捷键总开关取生产默认（开），保持热键注册路径与真实启动一致。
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

Map<String, Object?> _mapArguments(MethodCall call) {
  return Map<String, Object?>.from(call.arguments as Map);
}

Map<String, Object?> _decodeRenderStackPayload(String script) {
  const String marker = 'renderStack(';
  final int markerStart = script.indexOf(marker);
  expect(markerStart, greaterThanOrEqualTo(0));
  final int jsonStart = script.indexOf('{', markerStart + marker.length);
  expect(jsonStart, greaterThan(markerStart));

  bool inString = false;
  bool escaped = false;
  int depth = 0;
  int jsonEnd = -1;
  for (int i = jsonStart; i < script.length; i++) {
    final int code = script.codeUnitAt(i);
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (code == 0x5c) {
        escaped = true;
      } else if (code == 0x22) {
        inString = false;
      }
      continue;
    }
    if (code == 0x22) {
      inString = true;
    } else if (code == 0x7b) {
      depth++;
    } else if (code == 0x7d) {
      depth--;
      if (depth == 0) {
        jsonEnd = i + 1;
        break;
      }
    }
  }
  expect(jsonEnd, greaterThan(jsonStart));
  return Map<String, Object?>.from(
    jsonDecode(script.substring(jsonStart, jsonEnd)) as Map,
  );
}

Map<String, Object?>? _rootStrip(String renderJson) {
  final Map<String, Object?> payload = _decodeRenderStackPayload(renderJson);
  final Map<String, Object?> root = Map<String, Object?>.from(
    (payload['popups'] as List<Object?>).first as Map,
  );
  expect(root['id'], 'global-lookup-root');
  final String js = '${root['entriesJs']}${root['renderJs']}';
  // 渲染负载里的 JS 一个赋值一行：取 `window.__fushiSourceStrip = <json>;` 的 json。
  const String marker = 'window.__fushiSourceStrip = ';
  final int at = js.indexOf(marker);
  expect(
    at,
    greaterThanOrEqualTo(0),
    reason: 'renderJs 必须每次都写 __fushiSourceStrip',
  );
  final int start = at + marker.length;
  final String line = js.substring(start, js.indexOf('\n', start));
  expect(line, endsWith(';'));
  final Object? decoded = jsonDecode(
    line.replaceFirst(';', '', line.length - 1),
  );
  return decoded == null ? null : Map<String, Object?>.from(decoded as Map);
}

/// 根卡这次渲染带的提示（`window.__fushiNotice = <json>;`）；普通查词为 null。
Map<String, Object?>? _rootNotice(String renderJson) {
  final Map<String, Object?> payload = _decodeRenderStackPayload(renderJson);
  final Map<String, Object?> root = Map<String, Object?>.from(
    (payload['popups'] as List<Object?>).first as Map,
  );
  final String js = '${root['entriesJs']}${root['renderJs']}';
  final RegExpMatch? match = RegExp(
    r'window\.__fushiNotice = (.*);\n',
  ).firstMatch(js);
  expect(match, isNotNull, reason: 'renderJs 必须每次都写 __fushiNotice');
  final Object? decoded = jsonDecode(match!.group(1)!);
  return decoded == null ? null : Map<String, Object?>.from(decoded as Map);
}

({String source, int routeEpoch, int lookupEpoch}) _beginRoute(String json) {
  // beginLookup 的路由参数是一个不含嵌套的 JSON 对象。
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
  const MethodChannel channel = MethodChannel('app.fushi.reader/global_lookup');
  final _LookupAppModel appModel = _LookupAppModel();
  setUpAll(() async {
    final FushiDatabase db = await openLoadedMemoryDb();
    appModel.wireDatabaseForTesting(db);
    await wireMemoryPrefs(appModel, db: db);
    await appModel.dictRepo.loadFromDb();
    wireTempAppDirectory(appModel);
  });
  declareMemoryMediaSourceDb();

  late List<MethodCall> calls;

  Future<GlobalLookupController> startOverlay(WidgetTester tester) async {
    calls = <MethodCall>[];
    GlobalLookupController.platformOverride = true;
    addTearDown(() {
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
    final GlobalLookupController controller = GlobalLookupController.instance;
    // prepare 要异步读取弹窗静态资源目录，文件 I/O 只能在真实事件循环里完成。
    await tester.runAsync<void>(() => controller.start(appModel: appModel));
    await tester.pump();
    return controller;
  }

  List<String> renders() => calls
      .where((MethodCall c) => c.method == 'render')
      .map((MethodCall c) => _mapArguments(c)['json'] as String)
      .where((String json) => json.contains('renderStack('))
      .toList();

  int showAts() => calls.where((MethodCall c) => c.method == 'showAt').length;

  Future<void> sendFromRoot(String json, Map<String, Object?> message) async {
    final route = _beginRoute(json);
    final Map<String, Object?> stamped = <String, Object?>{
      ...message,
      '__frameId': 'global-lookup-root',
      '__source': route.source,
      '__routeEpoch': route.routeEpoch,
      '__lookupEpoch': route.lookupEpoch,
    };
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('jsMessage', <String, Object?>{
          'payload': jsonEncode(stamped),
        }),
      ),
      (_) {},
    );
  }

  testWidgets(
    'whole text shows the full source strip on the root card and a strip tap '
    're-looks-up in place from the tapped char',
    (WidgetTester tester) async {
      final GlobalLookupController controller = await startOverlay(tester);
      appModel.searchedTerms.clear();

      final bool shown = await controller.lookupWholeText('  猫が好き  ');
      expect(shown, isTrue);
      expect(showAts(), 1);
      expect(appModel.searchedTerms.last, '猫が好き');
      final String first = renders().single;
      // 全文逐字交给 popup.js；高亮是引擎吃下去的「猫」。
      expect(_rootStrip(first), <String, Object?>{
        'chars': <Object?>['猫', 'が', '好', 'き'],
        'highlight': <String, Object?>{'start': 0, 'length': 1},
      });
      expect(controller.debugRootSourceStrip?.miningSentence, '猫が好き');

      // 宿主回送：条上点了第 2 个字「好」。
      await sendFromRoot(first, <String, Object?>{
        'handler': 'sourceStripLookup',
        'args': <Object?>[2],
      });
      await tester.pump();
      await tester.pump();

      expect(appModel.searchedTerms.last, '好き');
      // 原地重查：不 hide / 不重新 showAt，窗口不动。
      expect(showAts(), 1);
      final String second = renders().last;
      expect(second, isNot(contains('beginLookup(')));
      expect(_rootStrip(second), <String, Object?>{
        'chars': <Object?>['猫', 'が', '好', 'き'],
        'highlight': <String, Object?>{'start': 2, 'length': 2},
      });
      expect(controller.debugRootSourceStrip?.scan.query, '好き');

      // 越界下标、非根卡发来的消息都不查。
      final int searches = appModel.searchedTerms.length;
      await sendFromRoot(first, <String, Object?>{
        'handler': 'sourceStripLookup',
        'args': <Object?>[99],
      });
      await tester.pump();
      expect(appModel.searchedTerms.length, searches);

      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    },
  );

  testWidgets(
    'a slow strip tap that resolves after a later tap does not overwrite it',
    (WidgetTester tester) async {
      final GlobalLookupController controller = await startOverlay(tester);
      expect(await controller.lookupWholeText('猫が好き'), isTrue);
      final String first = renders().single;

      // 先点「好」（慢查询，扣住），再点「が」（立刻返回）。
      final Completer<void> slow = Completer<void>();
      appModel.holds['好き'] = slow;
      addTearDown(appModel.holds.clear);
      await sendFromRoot(first, <String, Object?>{
        'handler': 'sourceStripLookup',
        'args': <Object?>[2],
      });
      await tester.pump();
      await sendFromRoot(first, <String, Object?>{
        'handler': 'sourceStripLookup',
        'args': <Object?>[1],
      });
      await tester.pump();
      await tester.pump();
      expect(controller.debugRootSourceStrip?.scan.query, 'が好き');
      final int rendersAfterLatest = renders().length;

      // 先点的那次结果晚到：不得把根卡 / 源文本条换回「好き」。
      slow.complete();
      await tester.pump();
      await tester.pump();
      expect(controller.debugRootSourceStrip?.scan.query, 'が好き');
      expect(renders().length, rendersAfterLatest);
      expect(
        (_rootStrip(renders().last)!['highlight']!
            as Map<String, Object?>)['start'],
        1,
      );

      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    },
  );

  testWidgets('a single word is not repeated in a strip above its headword', (
    WidgetTester tester,
  ) async {
    final GlobalLookupController controller = await startOverlay(tester);
    expect(await controller.lookupWholeText('猫'), isTrue);
    expect(_rootStrip(renders().single), isNull);
    // 条与词头重复时没有例句（与应用内查词页同一判据）。
    expect(controller.debugRootSourceStrip?.redundant, isTrue);
    expect(controller.debugRootSourceStrip?.miningSentence, '');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
  });

  testWidgets(
    'word lookups (lookupText) carry no strip and clear the last one',
    (WidgetTester tester) async {
      final GlobalLookupController controller = await startOverlay(tester);
      expect(await controller.lookupWholeText('猫が好き'), isTrue);
      expect(_rootStrip(renders().last), isNotNull);
      expect(await controller.lookupText('猫', autoRead: false), isTrue);
      expect(_rootStrip(renders().last), isNull);
      expect(controller.debugRootSourceStrip, isNull);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    },
  );

  testWidgets('blank whole text is refused so callers fall back', (
    WidgetTester tester,
  ) async {
    final GlobalLookupController controller = await startOverlay(tester);
    expect(await controller.lookupWholeText('   '), isFalse);
    expect(showAts(), 0);
  });

  // BUG-6296：触发了查词却取不到文字时，覆盖窗必须给一句提示（旧实现静默结束）。
  group('应用外查词取不到文字', () {
    // macOS 先问辅助功能授权：这里答已授权，未授权那条路不是这组要测的。
    setUp(
      () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
        FushiChannels.foregroundSelection,
        (MethodCall call) async => call.method == 'isAccessibilityTrusted',
      ),
    );
    tearDown(() {
      SelectionCapture.debugCaptureOverride = null;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        FushiChannels.foregroundSelection,
        null,
      );
    });

    Future<void> drain(WidgetTester tester) async {
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    }

    for (final String source in <String>[
      'hotkey',
      'gamepad',
      'mouse',
      'floatingBall',
    ]) {
      testWidgets('$source：没有选中文字时在覆盖窗里提示', (WidgetTester tester) async {
        final GlobalLookupController controller = await startOverlay(tester);
        appModel.searchedTerms.clear();
        SelectionCapture.debugCaptureOverride = () async => null;

        await controller.triggerSelectionLookup(source: source);

        expect(showAts(), 1);
        expect(_rootNotice(renders().single), <String, Object?>{
          'title': t.lookup_selection_empty_title,
          'hint': t.lookup_selection_empty_hint,
        });
        // 提示卡不是一次查词。
        expect(appModel.searchedTerms, isEmpty);
        await drain(tester);
      });
    }

    testWidgets('取词失败：写错误日志并显示原因，不说成「没有选中」', (WidgetTester tester) async {
      final GlobalLookupController controller = await startOverlay(tester);
      SelectionCapture.debugCaptureOverride = () async =>
          throw const SelectionCaptureException(
            SelectionCaptureFailure.clipboardBusy,
          );
      final int before = ErrorLogService.instance.entries.length;

      await controller.triggerSelectionLookup();

      expect(_rootNotice(renders().single), <String, Object?>{
        'title': t.lookup_selection_failed_title,
        'hint': t.lookup_selection_failed_clipboard_busy,
      });
      expect(ErrorLogService.instance.entries.length, before + 1);
      await drain(tester);
    });

    test('平台报错的原因原样带进提示', () {
      expect(
        GlobalLookupController.selectionCaptureFailureNotice(
          SelectionCaptureException(
            SelectionCaptureFailure.native,
            PlatformException(code: 'ax-failed'),
          ),
        ).hint,
        contains('ax-failed'),
      );
    });

    testWidgets('提示不留到下一张查词卡', (WidgetTester tester) async {
      final GlobalLookupController controller = await startOverlay(tester);
      expect(
        await controller.showNotice(const OverlayNotice(title: 'notice')),
        isTrue,
      );
      expect(_rootNotice(renders().last)?['title'], 'notice');
      SelectionCapture.debugCaptureOverride = () async => '猫';
      await controller.triggerSelectionLookup();
      expect(appModel.searchedTerms.last, '猫');
      expect(_rootNotice(renders().last), isNull);
      await drain(tester);
    });
  });
}
