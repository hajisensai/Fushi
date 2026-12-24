import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/popup_dictionary_page.dart';
import 'package:fushi/src/utils/components/clipboard_lookup_text_panel.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';
import '../helpers/fake_dictionary_lookup.dart';
import '../helpers/shaped_lookup_text_test_helpers.dart';

class PopupTestAppModel extends AppModel {
  PopupTestAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    wireMemoryHost(this, _testHost);
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _PopupTestAppModelTheme
        ? theme
        : (_PopupTestAppModelTheme(theme)..onPreferencesLoaded()),
  );

  @override
  int get maximumTerms => 10;

  @override
  List<String> get enabledAudioSources => const <String>[];

  @override
  MediaHistoryRepository get mediaHistoryRepo =>
      NoopSearchHistoryRepository(() => super.mediaHistoryRepo);

  @override
  void addToDictionaryHistory({required DictionarySearchResult result}) {}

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
        prefsRepo is _PopupTestAppModelPrefs
            ? prefsRepo
            : _PopupTestAppModelPrefs(prefsRepo),
      );
}

/// [PopupTestAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _PopupTestAppModelPrefs extends PreferencesRepository {
  _PopupTestAppModelPrefs(super.base) : super.sharing();

  @override
  double get popupMaxWidth => 400;

  @override
  double get dictionaryFontSize => 16;
}

/// [PopupTestAppModel] 覆写的 [ThemeNotifier] 成员。
class _PopupTestAppModelTheme extends ThemeNotifier {
  _PopupTestAppModelTheme(super.base) : super.sharing();

  @override
  double get appUiScale => 1.0;
}

Widget buildTestApp({required AppModel appModel, required Widget home}) {
  return ProviderScope(
    overrides: [
      appProvider.overrideWith((ref) => appModel),
      ...popupMiningTargetTestOverrides(),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        navigatorKey: appModel.navigatorKey,
        builder: (context, child) => child ?? const SizedBox.shrink(),
        home: home,
      ),
    ),
  );
}

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

void main() {
  setUp(() async => _testHost = await openMemoryHost());
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  final List<String> launchedUrls = <String>[];

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    launchedUrls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          (MethodCall call) async {
            if (call.method == 'launch') {
              final args = Map<Object?, Object?>.from(call.arguments as Map);
              launchedUrls.add(args['url'] as String);
            }
            return true;
          },
        );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          null,
        );
  });

  testWidgets('renders an in-app close button when requested', (
    WidgetTester tester,
  ) async {
    bool closed = false;
    final AppModel appModel = PopupTestAppModel();

    await tester.pumpWidget(
      buildTestApp(
        appModel: appModel,
        home: PopupDictionaryPage(
          lookupEventSource: SrsLookupSource.global,
          searchTerm: 'search',
          closeInApp: () => closed = true,
          autoSearchOnOpen: false,
        ),
      ),
    );

    await tester.pump();

    final Finder closeButton = find.byKey(
      const ValueKey<String>('popup_dictionary_close_button'),
    );

    expect(closeButton, findsOneWidget);

    await tester.tap(closeButton);
    await tester.pump();

    expect(closed, isTrue);
  });

  testWidgets('desktop lookup opens in-app instead of launching fushi url', (
    WidgetTester tester,
  ) async {
    final AppModel appModel = PopupTestAppModel();

    await tester.pumpWidget(
      buildTestApp(
        appModel: appModel,
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );

    unawaited(
      appModel.popupDictionary.openPopupDictionaryLookup(searchTerm: 'search'),
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('popup_dictionary_close_button')),
      findsOneWidget,
    );
    expect(launchedUrls, isEmpty);

    await tester.tap(
      find.byKey(const ValueKey<String>('popup_dictionary_close_button')),
    );
    await tester.pump();
  });

  testWidgets('desktop popup dialog renders inside a compact window', (
    WidgetTester tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 240);
    addTearDown(tester.view.reset);
    final AppModel appModel = PopupTestAppModel();

    await tester.pumpWidget(
      buildTestApp(
        appModel: appModel,
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );

    unawaited(
      appModel.popupDictionary.openPopupDictionaryLookup(searchTerm: 'search'),
    );
    await tester.pump();
    await tester.pump();

    expect(tester.takeException(), isNull);

    final Rect dialogRect = tester.getRect(find.byType(Dialog));

    expect(dialogRect.left, greaterThanOrEqualTo(0));
    expect(dialogRect.top, greaterThanOrEqualTo(0));
    expect(dialogRect.right, lessThanOrEqualTo(320));
    expect(dialogRect.bottom, lessThanOrEqualTo(240));
  });

  testWidgets('exposes stable popup search targets for desktop drive', (
    WidgetTester tester,
  ) async {
    final AppModel appModel = PopupTestAppModel();

    await tester.pumpWidget(
      buildTestApp(
        appModel: appModel,
        home: PopupDictionaryPage(
          lookupEventSource: SrsLookupSource.global,
          searchTerm: 'search',
          closeInApp: () {},
          autoSearchOnOpen: false,
        ),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('popup_dictionary_search_field')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('popup_dictionary_search_button')),
      findsOneWidget,
    );
    expect(find.byType(FushiOverlayScaffold), findsOneWidget);
  });

  testWidgets('popup search bar submits trimmed query from button', (
    WidgetTester tester,
  ) async {
    final AppModel appModel = PopupTestAppModel();
    final TextEditingController controller = TextEditingController(
      text: '  日本語  ',
    );
    final FocusNode focusNode = FocusNode();
    final List<String> submitted = <String>[];
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      buildTestApp(
        appModel: appModel,
        home: Scaffold(
          body: PopupDictionarySearchBar(
            controller: controller,
            focusNode: focusNode,
            onClose: null,
            onSubmit: submitted.add,
          ),
        ),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('popup_dictionary_search_button')),
    );
    await tester.pump();

    expect(submitted, <String>['日本語']);
  });

  testWidgets('popup search bar submits trimmed query from keyboard action', (
    WidgetTester tester,
  ) async {
    final AppModel appModel = PopupTestAppModel();
    final TextEditingController controller = TextEditingController();
    final FocusNode focusNode = FocusNode();
    final List<String> submitted = <String>[];
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      buildTestApp(
        appModel: appModel,
        home: Scaffold(
          body: PopupDictionarySearchBar(
            controller: controller,
            focusNode: focusNode,
            onClose: null,
            onSubmit: submitted.add,
          ),
        ),
      ),
    );

    final Finder searchField = find.byKey(
      const ValueKey<String>('popup_dictionary_search_field'),
    );
    await tester.showKeyboard(searchField);
    await tester.enterText(searchField, '  keyboard  ');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();

    expect(submitted, <String>['keyboard']);
  });

  testWidgets('base popup layer wires tap outside for in-app popup', (
    WidgetTester tester,
  ) async {
    final AppModel appModel = PopupTestAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);

    await tester.pumpWidget(
      buildTestApp(
        appModel: appModel,
        home: PopupDictionaryPage(
          lookupEventSource: SrsLookupSource.global,
          searchTerm: 'search',
          closeInApp: () {},
          autoSearchOnOpen: false,
        ),
      ),
    );

    final Finder searchField = find.byKey(
      const ValueKey<String>('popup_dictionary_search_field'),
    );
    await tester.showKeyboard(searchField);
    await tester.enterText(searchField, 'search');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();

    final DictionaryPopupLayer layer = tester.widget(
      find.byType(DictionaryPopupLayer),
    );

    expect(layer.onTapOutside, isNotNull);
  });

  testWidgets('base popup layer disables swipe dismiss inside popup host', (
    WidgetTester tester,
  ) async {
    final AppModel appModel = PopupTestAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);

    await tester.pumpWidget(
      buildTestApp(
        appModel: appModel,
        home: PopupDictionaryPage(
          lookupEventSource: SrsLookupSource.global,
          searchTerm: 'search',
          closeInApp: () {},
          autoSearchOnOpen: false,
        ),
      ),
    );

    final Finder searchField = find.byKey(
      const ValueKey<String>('popup_dictionary_search_field'),
    );
    await tester.showKeyboard(searchField);
    await tester.enterText(searchField, 'search');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();

    final DictionaryPopupLayer layer = tester.widget(
      find.byType(DictionaryPopupLayer),
    );

    expect(layer.swipeDismissible, isFalse);
  });

  testWidgets('renders a generic source text panel outside the WebView stack', (
    WidgetTester tester,
  ) async {
    final AppModel appModel = PopupTestAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);

    await tester.pumpWidget(
      buildTestApp(
        appModel: appModel,
        home: PopupDictionaryPage(
          lookupEventSource: SrsLookupSource.global,
          searchTerm: 'あいうえおか',
          closeInApp: () {},
          autoSearchOnOpen: false,
        ),
      ),
    );

    expect(find.byType(SourceLookupTextPanel), findsOneWidget);
    expect(find.textContaining('Clipboard'), findsNothing);
    expect(find.textContaining('剪贴板'), findsNothing);

    await tester.tapAt(
      shapedGraphemeCenter(
        tester,
        'う',
        within: find.byType(SourceLookupTextPanel),
      ),
    );
    await tester.pump();

    // Yomitan 式扫描：点第 3 个字查的是后缀 'うえおか'，但条上的整句与搜索框里的整句都
    // 留着不动，只有高亮跨度挪到被点的那个字上。此前这里两处都会被换成 'うえおか'——
    // 被点字左边的 'あい' 就此从条上消失，用户再想点回去已经没得点。
    final PopupDictionarySearchBar searchBar = tester.widget(
      find.byType(PopupDictionarySearchBar),
    );
    expect(searchBar.controller.text, 'あいうえおか');

    final SourceLookupTextPanel panel = tester.widget(
      find.byType(SourceLookupTextPanel),
    );
    expect(panel.text, 'あいうえおか');
    expect(panel.highlight?.start, 2, reason: '高亮锚在被点的那个字素簇上，不再恒归零。');
  });

  test('source guard: popup dictionary consumes layer visibility', () {
    final String popup = File(
      'lib/src/pages/implementations/popup_dictionary_page.dart',
    ).readAsStringSync();
    final String model = File(
      'lib/src/models/app_model.dart',
    ).readAsStringSync();

    expect(
      popup,
      contains('SourceLookupTextPanel'),
      reason:
          'non-clipboard popup queries need the same clickable source '
          'text panel outside the WebView.',
    );
    // TODO-951 症状C + TODO-1379：可见层满卡渲染、隐藏层（常驻热槽/挂起冷层）经共享
    // parkedPopupLayer 停到真·屏外（screen.width+8）继续预热——BUG-135 单一真相，与
    // reader/video/首页三宿主同机制。卡片局部坐标 `cardWidth + 8` + IgnorePointer 挡
    // 不住 Android 原生 WebView 平台视图截触摸（弹窗滚动/点击全死），禁止回退。
    expect(
      popup,
      contains('parkedPopupLayer('),
      reason:
          'external popup layers must run through the shared BUG-135 '
          'parking geometry (true off-screen park).',
    );
    expect(
      popup,
      contains('visible: entry.visible'),
      reason:
          'external popup layers must honor controller visibility before '
          'any hidden/preload state can be safe.',
    );
    expect(
      popup,
      isNot(contains('left: cardWidth + 8')),
      reason:
          'TODO-1379: card-local parking keeps the hidden native WebView '
          'on-screen where it eats touches; park off-screen instead.',
    );
    expect(
      popup,
      contains('keepWebViewWarm: entry.isWarmSlot'),
      reason:
          'external popup must keep the warm slot WebView pre-warmed to '
          'kill the per-lookup flash (TODO-951 symptom C).',
    );
    // BUG-914：popup 首查的 [popup-perf] 裸计时探针（Stopwatch + debugPrint）属发布版
    // 噪声已移除，此处不再断言其存在；「已删且不回归」由 dict_perf_probe_removal_guard_test
    // 的 popupPagePath -> [popup-perf] 用例接管。
    expect(
      model,
      contains('_attachMediaSourceDatabase(session)'),
      reason: 'popup init must attach MediaSource prefs to the popup DB.',
    );
    expect(
      model,
      contains('ReaderFushiSource.instance.initialise()'),
      reason: 'popup init must hydrate ReaderFushiSource preferences.',
    );
  });

  testWidgets(
    'TODO-708 P3: search bar shown by default (PROCESS_TEXT / standalone)',
    (WidgetTester tester) async {
      final AppModel appModel = PopupTestAppModel();

      await tester.pumpWidget(
        buildTestApp(
          appModel: appModel,
          home: PopupDictionaryPage(
            lookupEventSource: SrsLookupSource.global,
            searchTerm: 'search',
            closeInApp: () {},
            autoSearchOnOpen: false,
          ),
        ),
      );
      await tester.pump();

      // 默认 showSearchBar=true：搜索输入框 + 关闭按钮都在。
      expect(
        find.byKey(const ValueKey<String>('popup_dictionary_search_field')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('popup_dictionary_close_button')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'TODO-708 P3: point-lookup entry hides search bar, keeps close button',
    (WidgetTester tester) async {
      bool closed = false;
      final AppModel appModel = PopupTestAppModel();

      await tester.pumpWidget(
        buildTestApp(
          appModel: appModel,
          home: PopupDictionaryPage(
            lookupEventSource: SrsLookupSource.global,
            searchTerm: 'search',
            closeInApp: () => closed = true,
            autoSearchOnOpen: false,
            // 悬浮字幕点字入口：回旧「4.1」轻形态，无搜索输入框。
            showSearchBar: false,
          ),
        ),
      );
      await tester.pump();

      // 无搜索输入框 / 搜索按钮 / 搜索栏组件。
      expect(
        find.byKey(const ValueKey<String>('popup_dictionary_search_field')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('popup_dictionary_search_button')),
        findsNothing,
      );
      expect(find.byType(PopupDictionarySearchBar), findsNothing);

      // 关闭按钮仍恒在、恒可关（独立于搜索栏，never-break 关闭能力）。
      final Finder closeButton = find.byKey(
        const ValueKey<String>('popup_dictionary_close_button'),
      );
      expect(closeButton, findsOneWidget);
      await tester.tap(closeButton);
      await tester.pump();
      expect(closed, isTrue);
    },
  );

  testWidgets(
    'anchored point-lookup renders the card beside the anchor, not a bare '
    'scrim',
    (WidgetTester tester) async {
      // 截屏识字 / 悬浮字幕点字都带 anchorRect。LayoutBuilder 里直接返回 Positioned
      // 会抛 StackParentData 类型错，卡片整张画不出来，只剩一层透明关闭层（真机上是
      // 一层灰、点什么都没反应）。这里真渲染这条分支，而不只扫源码。
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      bool closed = false;
      final AppModel appModel = PopupTestAppModel();
      const Rect anchor = Rect.fromLTWH(600, 80, 24, 24);

      await tester.pumpWidget(
        buildTestApp(
          appModel: appModel,
          home: PopupDictionaryPage(
            lookupEventSource: SrsLookupSource.global,
            searchTerm: 'search',
            closeInApp: () => closed = true,
            autoSearchOnOpen: false,
            showSearchBar: false,
            anchorRect: anchor,
            subtitleWindowRect: const Rect.fromLTWH(200, 76, 900, 32),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      // 开页就种下的热槽停在屏外、不认领命中；这里找的是在屏上的那张卡。
      final Finder card = find.byType(FushiPopupSurface).hitTestable();
      expect(card, findsOneWidget);
      final Rect cardRect = tester.getRect(card);
      expect(cardRect.width, greaterThan(0));
      expect(cardRect.height, greaterThan(0));
      // 避让整条字幕窗：卡片落在字幕窗下方，不盖住被点的那一行。
      expect(cardRect.top, greaterThanOrEqualTo(108));

      // 卡片外仍是透明关闭层：点空白处关闭。
      await tester.tapAt(const Offset(20, 780));
      await tester.pump();
      expect(closed, isTrue);
    },
  );

  test(
    'TODO-708 P3: popup_main routes point-lookup (anchorRect) to no search bar',
    () {
      // 入口分流守卫（源码级）：悬浮字幕点字宿主 popup_main 只在 _anchorPhysical == null
      // 时保留搜索栏；非空（点字入口）传 showSearchBar: false。防回归误删/误传全局。
      final String popupMain = File('lib/popup_main.dart').readAsStringSync();
      expect(
        popupMain,
        contains('showSearchBar: _anchorPhysical == null'),
        reason:
            'floating-lyric point-lookup (anchorRect != null) must hide the '
            'search bar; PROCESS_TEXT / standalone (anchorRect == null) keep it.',
      );
    },
  );
}
