import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart';
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import 'package:fushi/src/lookup/popup_dictionary_entry.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/fake_dictionary_lookup.dart';
import '../helpers/fixed_popup_dictionary_entry.dart';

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

  @override
  DictionaryLookupService get dictionaryLookup => _fakeLookupService;
  late final DictionaryLookupService _fakeLookupService = FakeDictionaryLookup(
    this,
    fakeLookup,
  );

  Future<DictionarySearchResult> fakeLookup(
    LookupQuery query, {
    bool useCache = true,
    bool allowRemoteLookup = true,
  }) async {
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

Map<String, Object?> _mapArguments(MethodCall call) {
  return Map<String, Object?>.from(call.arguments as Map);
}

double _number(Object? value) => (value as num).toDouble();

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

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();
  const MethodChannel channel = MethodChannel('app.fushi.reader/global_lookup');
  // GlobalLookupController is a singleton whose start() binds the FIRST app
  // model only; every case must share it or later renders lose their context.
  final _LookupAppModel appModel = _LookupAppModel();
  // 初始化完成的进程形态：库会话开着、偏好与词典仓库已装载（卡片投影读词典选择，没装载就抛，
  // BUG-5637），来源偏好接了库（每条用例各自一份，见 declareMemoryMediaSourceDb）。
  setUpAll(() async {
    final FushiDatabase db = await openLoadedMemoryDb();
    appModel.wireDatabaseForTesting(db);
    await wireMemoryPrefs(appModel, db: db);
    await appModel.dictRepo.loadFromDb();
    wireTempAppDirectory(appModel);
  });
  declareMemoryMediaSourceDb();

  testWidgets(
    'attached physical placement uses its viewport and does not leak to desktop lookup',
    (WidgetTester tester) async {
      final List<MethodCall> calls = <MethodCall>[];
      final List<Map<String, Object?>> showAtCalls = <Map<String, Object?>>[];
      const double monitorDpr = 1.5;
      const Rect anchor = Rect.fromLTWH(-1840.25, -120.5, 24.0, 26.0);
      const Rect viewport = Rect.fromLTWH(-1920.0, -180.0, 1600.0, 900.0);

      GlobalLookupController.platformOverride = true;
      addTearDown(() {
        GlobalLookupController.instance.setPhysicalCap();
        GlobalLookupController.platformOverride = null;
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      });

      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        MethodCall call,
      ) async {
        calls.add(call);
        if (call.method == 'showAt') {
          final Map<String, Object?> args = _mapArguments(call);
          showAtCalls.add(args);
          final int x = args['x'] as int;
          final int y = args['y'] as int;
          return <String, Object?>{
            'ok': true,
            'workW': viewport.width,
            'workH': viewport.height,
            'cursorWorkX': x - viewport.left.round(),
            'cursorWorkY': y - viewport.top.round(),
            'monitorDpr': monitorDpr,
          };
        }
        if (call.method == 'isWebViewReady') return true;
        if (call.method == 'isShowing') return false;
        return null;
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: appModel.navigatorKey,
          builder: (BuildContext context, Widget? child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(devicePixelRatio: 1.75),
            child: child ?? const SizedBox.shrink(),
          ),
          home: const SizedBox.shrink(),
        ),
      );
      await tester.pump();

      final GlobalLookupController controller = GlobalLookupController.instance;
      // prepare 要异步读取弹窗静态资源目录，文件 I/O 只能在真实事件循环里完成。
      await tester.runAsync<void>(() => controller.start(appModel: appModel));
      await tester.pump();

      final bool attachedResult = await controller.lookupText(
        '附着词',
        autoRead: false,
        physicalPlacement: const GlobalLookupPhysicalPlacement(
          anchorScreenRect: anchor,
          destinationViewportScreenRect: viewport,
        ),
      );
      expect(
        attachedResult,
        isTrue,
        reason:
            'native calls: ${calls.map((MethodCall call) => call.method).toList()}',
      );
      expect(showAtCalls, hasLength(1));

      final Map<String, Object?> attachedShow = showAtCalls.single;
      expect(attachedShow['x'], anchor.left.round());
      expect(attachedShow['y'], anchor.top.round());
      expect(attachedShow['width'], isA<int>());
      expect(attachedShow['height'], isA<int>());
      expect(attachedShow['width'], greaterThan(420));
      expect(attachedShow['height'], greaterThan(600));
      expect(attachedShow['atCursor'], isFalse);
      expect(attachedShow['capW'], viewport.width.round());
      expect(attachedShow['capH'], viewport.height.round());
      expect(attachedShow['capX'], anchor.left.round() - viewport.left.round());
      expect(attachedShow['capY'], anchor.top.round() - viewport.top.round());

      final MethodCall attachedRender = calls.singleWhere(
        (MethodCall call) => call.method == 'render',
      );
      final Map<String, Object?> renderArgs = _mapArguments(attachedRender);
      final Map<String, Object?> renderPayload = _decodeRenderStackPayload(
        renderArgs['json'] as String,
      );
      final List<Object?> popups = renderPayload['popups'] as List<Object?>;
      expect(popups, hasLength(1));
      final Map<String, Object?> root = Map<String, Object?>.from(
        popups.single as Map,
      );
      final Map<String, Object?> frame = Map<String, Object?>.from(
        root['frame'] as Map,
      );
      final int showX = attachedShow['x'] as int;
      final int showY = attachedShow['y'] as int;
      final Rect frameOnScreen = Rect.fromLTWH(
        showX + _number(frame['left']) * monitorDpr,
        showY + _number(frame['top']) * monitorDpr,
        _number(frame['width']) * monitorDpr,
        _number(frame['height']) * monitorDpr,
      );
      expect(frameOnScreen.left, greaterThanOrEqualTo(viewport.left - 1e-6));
      expect(frameOnScreen.top, greaterThanOrEqualTo(viewport.top - 1e-6));
      expect(frameOnScreen.right, lessThanOrEqualTo(viewport.right + 1e-6));
      expect(frameOnScreen.bottom, lessThanOrEqualTo(viewport.bottom + 1e-6));
      expect(
        frameOnScreen.bottom <= anchor.top + 1e-6 ||
            frameOnScreen.top >= anchor.bottom - 1e-6,
        isTrue,
        reason: 'root card must be above or below the hit word, never over it',
      );

      final int attachedWidth = attachedShow['width'] as int;
      final int attachedHeight = attachedShow['height'] as int;
      // Seed the singleton with the kind of cap left by a previous galCard
      // session. The next desktop route must ignore both the cap and viewport
      // state while computing its initial size and showAt arguments.
      controller.setPhysicalCap(
        width: 180,
        height: 180,
        workWidth: 700,
        workHeight: 500,
        workOriginX: 17,
        workOriginY: 23,
      );
      final bool ordinaryResult = await controller.lookupText(
        '普通词',
        autoRead: false,
      );
      expect(ordinaryResult, isTrue);
      expect(showAtCalls, hasLength(2));

      final Map<String, Object?> ordinaryShow = showAtCalls[1];
      expect(ordinaryShow['atCursor'], isTrue);
      expect(ordinaryShow['x'], 0);
      expect(ordinaryShow['y'], 0);
      expect(ordinaryShow['capW'], 0);
      expect(ordinaryShow['capH'], 0);
      expect(ordinaryShow['capX'], 0);
      expect(ordinaryShow['capY'], 0);
      expect(
        ordinaryShow['width'],
        attachedWidth,
        reason: 'initial size stays tied to the main Flutter DPR across routes',
      );
      expect(ordinaryShow['height'], attachedHeight);

      // Let the ready-driven safety timer complete before the test isolate tears
      // down the mock channel; the handler deliberately acknowledges that path.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    },
  );

  testWidgets(
    'logical text-overlay anchor near the screen bottom flips the root card '
    'above the word instead of covering it (BUG-2774)',
    (WidgetTester tester) async {
      final List<MethodCall> calls = <MethodCall>[];
      final List<Map<String, Object?>> showAtCalls = <Map<String, Object?>>[];
      // Main-window DPR and the anchor monitor share one scale, as in the
      // reported single-monitor game setup.
      const double dpr = 1.75;
      // 台词浮窗贴屏幕底：被点的词（逻辑 px）离工作区底边只剩几十 px，
      // 420x600 的卡片放不下，只能翻到词上方。
      const Rect workArea = Rect.fromLTWH(0, 0, 2560, 1400);
      const Rect wordLogical = Rect.fromLTWH(560.0, 700.0, 48.0, 28.0);

      GlobalLookupController.platformOverride = true;
      addTearDown(() {
        GlobalLookupController.instance.setPhysicalCap();
        GlobalLookupController.platformOverride = null;
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      });

      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        MethodCall call,
      ) async {
        calls.add(call);
        if (call.method == 'showAt') {
          final Map<String, Object?> args = _mapArguments(call);
          showAtCalls.add(args);
          return <String, Object?>{
            'ok': true,
            'workW': workArea.width,
            'workH': workArea.height,
            'cursorWorkX': (args['x'] as int) - workArea.left.round(),
            'cursorWorkY': (args['y'] as int) - workArea.top.round(),
            'monitorDpr': dpr,
          };
        }
        if (call.method == 'isWebViewReady') return true;
        if (call.method == 'isShowing') return false;
        return null;
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: appModel.navigatorKey,
          builder: (BuildContext context, Widget? child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(devicePixelRatio: dpr),
            child: child ?? const SizedBox.shrink(),
          ),
          home: const SizedBox.shrink(),
        ),
      );
      await tester.pump();

      final GlobalLookupController controller = GlobalLookupController.instance;
      // prepare 要异步读取弹窗静态资源目录，文件 I/O 只能在真实事件循环里完成。
      await tester.runAsync<void>(() => controller.start(appModel: appModel));
      await tester.pump();

      final bool result = await controller.lookupText(
        '何気なく',
        autoRead: false,
        anchorScreenRect: wordLogical,
      );
      expect(result, isTrue);
      expect(showAtCalls, hasLength(1));
      final Map<String, Object?> shown = showAtCalls.single;
      expect(shown['atCursor'], isFalse);

      final Map<String, Object?> renderPayload = _decodeRenderStackPayload(
        _mapArguments(
              calls.singleWhere((MethodCall call) => call.method == 'render'),
            )['json']
            as String,
      );
      final Map<String, Object?> root = Map<String, Object?>.from(
        (renderPayload['popups'] as List<Object?>).single as Map,
      );
      final Map<String, Object?> frame = Map<String, Object?>.from(
        root['frame'] as Map,
      );
      final int showX = shown['x'] as int;
      final int showY = shown['y'] as int;
      final Rect frameOnScreen = Rect.fromLTWH(
        showX + _number(frame['left']) * dpr,
        showY + _number(frame['top']) * dpr,
        _number(frame['width']) * dpr,
        _number(frame['height']) * dpr,
      );
      final Rect wordPhysical = Rect.fromLTRB(
        wordLogical.left * dpr,
        wordLogical.top * dpr,
        wordLogical.right * dpr,
        wordLogical.bottom * dpr,
      );
      expect(frameOnScreen.top, greaterThanOrEqualTo(workArea.top - 1e-6));
      expect(frameOnScreen.bottom, lessThanOrEqualTo(workArea.bottom + 1e-6));
      expect(
        frameOnScreen.bottom,
        lessThanOrEqualTo(wordPhysical.top + 1),
        reason:
            'no room below the word: the root card must sit above it, never '
            'be clamped up over it (frame=$frameOnScreen word=$wordPhysical)',
      );

      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    },
  );

  testWidgets(
    'vertical caption anchor puts the root card beside its column, and the '
    'next horizontal lookup goes back to above / below',
    (WidgetTester tester) async {
      final List<MethodCall> calls = <MethodCall>[];
      final List<Map<String, Object?>> showAtCalls = <Map<String, Object?>>[];
      // Main-window DPR and the anchor monitor share one scale, as in the
      // reported single-monitor game setup.
      const double dpr = 1.75;
      const Rect workArea = Rect.fromLTWH(0, 0, 2560, 1400);

      GlobalLookupController.platformOverride = true;
      addTearDown(() {
        GlobalLookupController.instance.setPhysicalCap();
        GlobalLookupController.platformOverride = null;
        binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
      });

      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        MethodCall call,
      ) async {
        calls.add(call);
        if (call.method == 'showAt') {
          final Map<String, Object?> args = _mapArguments(call);
          showAtCalls.add(args);
          return <String, Object?>{
            'ok': true,
            'workW': workArea.width,
            'workH': workArea.height,
            'cursorWorkX': (args['x'] as int) - workArea.left.round(),
            'cursorWorkY': (args['y'] as int) - workArea.top.round(),
            'monitorDpr': dpr,
          };
        }
        if (call.method == 'isWebViewReady') return true;
        if (call.method == 'isShowing') return false;
        return null;
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: appModel.navigatorKey,
          builder: (BuildContext context, Widget? child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(devicePixelRatio: dpr),
            child: child ?? const SizedBox.shrink(),
          ),
          home: const SizedBox.shrink(),
        ),
      );
      await tester.pump();

      final GlobalLookupController controller = GlobalLookupController.instance;
      // prepare 要异步读取弹窗静态资源目录，文件 I/O 只能在真实事件循环里完成。
      await tester.runAsync<void>(() => controller.start(appModel: appModel));
      await tester.pump();

      Future<({Rect card, Rect word})> lookupAt(
        Rect logical, {
        required bool vertical,
      }) async {
        calls.clear();
        showAtCalls.clear();
        final bool ok = await controller.lookupText(
          '何気なく',
          autoRead: false,
          anchorScreenRect: logical,
          verticalAnchor: vertical,
        );
        expect(ok, isTrue);
        final Map<String, Object?> shown = showAtCalls.single;
        final Map<String, Object?> payload = _decodeRenderStackPayload(
          _mapArguments(
                calls.singleWhere((MethodCall call) => call.method == 'render'),
              )['json']
              as String,
        );
        final Map<String, Object?> frame = Map<String, Object?>.from(
          ((payload['popups'] as List<Object?>).single as Map)['frame'] as Map,
        );
        final Rect card = Rect.fromLTWH(
          (shown['x'] as int) + _number(frame['left']) * dpr,
          (shown['y'] as int) + _number(frame['top']) * dpr,
          _number(frame['width']) * dpr,
          _number(frame['height']) * dpr,
        );
        expect(card.left, greaterThanOrEqualTo(workArea.left - 1e-6));
        expect(card.right, lessThanOrEqualTo(workArea.right + 1e-6));
        expect(card.top, greaterThanOrEqualTo(workArea.top - 1e-6));
        expect(card.bottom, lessThanOrEqualTo(workArea.bottom + 1e-6));
        return (
          card: card,
          word: Rect.fromLTRB(
            logical.left * dpr,
            logical.top * dpr,
            logical.right * dpr,
            logical.bottom * dpr,
          ),
        );
      }

      // 左半屏的列：卡在右侧（盖住的是已经读过的列）。
      const Rect leftColumn = Rect.fromLTWH(300.0, 200.0, 40.0, 26.0);
      ({Rect card, Rect word}) placed = await lookupAt(
        leftColumn,
        vertical: true,
      );
      expect(placed.card.left, greaterThanOrEqualTo(placed.word.right - 1));

      // 贴屏幕右缘的列：右侧放不下，卡在左侧。
      placed = await lookupAt(
        const Rect.fromLTWH(1380.0, 200.0, 40.0, 26.0),
        vertical: true,
      );
      expect(placed.card.right, lessThanOrEqualTo(placed.word.left + 1));

      // 竖排标记不留给下一次横排查词：回到上 / 下。
      placed = await lookupAt(leftColumn, vertical: false);
      expect(
        placed.card.top >= placed.word.bottom - 1 ||
            placed.card.bottom <= placed.word.top + 1,
        isTrue,
      );

      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
    },
  );
}
