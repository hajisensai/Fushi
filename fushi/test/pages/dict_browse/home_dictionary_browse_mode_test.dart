import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/models/dictionary_page_mode.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_view.dart';
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/fake_dictionary_lookup.dart';
import '../../helpers/fake_inappwebview_platform.dart';
import '../../helpers/memory_prefs.dart';
import '../../helpers/noop_search_history.dart';
import '../../helpers/test_platform_services.dart';

/// 词典页的「查词 / 翻阅」（spec 2026-12-10-mdx-browse-mode §7.1）：
/// - 宽屏页头有模式开关，切到翻阅整块换成三栏，并把搜索框里的词带过去；会话内记住；
/// - 窄屏没有开关，搜索行有「翻阅」，点了推入翻阅候选页，系统返回先退这一层。
class _BrowseModeAppModel extends AppModel {
  _BrowseModeAppModel() : super(testPlatformServices()) {
    wireMemoryHost(this, _testHost);
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _Theme ? theme : (_Theme(theme)..onPreferencesLoaded()),
  );

  @override
  int get maximumTerms => 10;

  @override
  List<String> get enabledAudioSources => const <String>[];

  @override
  List<AudioSourceConfig> get audioSourceConfigs => const <AudioSourceConfig>[];

  @override
  MediaHistoryRepository get mediaHistoryRepo =>
      NoopSearchHistoryRepository(() => super.mediaHistoryRepo);

  @override
  void addToDictionaryHistory({required DictionarySearchResult result}) {}

  @override
  DictionaryLookupService get dictionaryLookup => _lookup;
  late final DictionaryLookupService _lookup = FakeDictionaryLookup(
    this,
    (
      LookupQuery query, {
      bool useCache = true,
      bool allowRemoteLookup = true,
    }) async => DictionarySearchResult(
      searchTerm: query.rawTerm,
      // 有一条结果：查词结果屏（持有 _resultWebViewKey / _resultStackKey）真的挂上。
      entries: <DictionaryEntry>[
        DictionaryEntry(
          dictionaryName: 'Test',
          word: query.rawTerm,
          meaning: '<p>${query.rawTerm}</p>',
        ),
      ],
    ),
  );

  // 本测试不装词典库：翻阅的词典组读这两项，给「没有 MDX 词典」的空态。
  @override
  DictionarySelection get lookupSelection => DictionarySelection.nothingHidden;

  @override
  List<Dictionary> get lookupViewDictionaries => const <Dictionary>[];

  @override
  DictionaryRepository get dictRepo =>
      databaseSessionForTesting == null ? _unwired : super.dictRepo;

  late final _Dict _unwired = _Dict(unwiredTestDatabase());

  @override
  void wireDatabaseForTesting(
    FushiDatabase db, {
    DictionaryRepository? dictionaryRepository,
  }) => super.wireDatabaseForTesting(
    db,
    dictionaryRepository:
        dictionaryRepository ??
        _Dict(
          db,
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
  );
}

class _Theme extends ThemeNotifier {
  _Theme(super.base) : super.sharing();

  @override
  double get appUiScale => 1.0;
}

class _Dict extends DictionaryRepository {
  _Dict(super.db, {super.onHistoryLoaded, super.isLowMemory});

  @override
  List<DictionarySearchResult> get dictionaryHistory =>
      <DictionarySearchResult>[];

  @override
  List<Dictionary> get dictionaries => <Dictionary>[
    Dictionary(name: 'Test', formatKey: 'test', order: 0),
  ];
}

Widget _wrap(_BrowseModeAppModel appModel) => ProviderScope(
  overrides: <Override>[
    appProvider.overrideWith((ref) => appModel),
    platformServicesProvider.overrideWithValue(testPlatformServices()),
  ],
  child: TranslationProvider(
    child: MaterialApp(
      navigatorKey: appModel.navigatorKey,
      home: const Scaffold(body: HomeDictionaryPage()),
    ),
  ),
);

late MemoryHost _testHost;

void main() {
  setUp(() async => _testHost = await openMemoryHost());
  declareMemoryMediaSourceDb();
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(installFakeInAppWebViewPlatform);

  setUp(() {
    LocaleSettings.setLocale(AppLocale.zhCn);
    DesktopLookupService.instance.debugReset();
    DictBrowseSession.lastWideMode = DictionaryPageMode.lookup;
  });

  tearDown(() {
    DesktopLookupService.instance.debugReset();
    DictBrowseSession.lastWideMode = DictionaryPageMode.lookup;
  });

  group('翻阅隐藏时（BUG-6244）', () {
    testWidgets('宽屏隐藏模式开关，即使 lastWideMode=browse 仍仅渲染查词页', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(tester.view.reset);
      DictBrowseSession.lastWideMode = DictionaryPageMode.browse;
      final _BrowseModeAppModel appModel = _BrowseModeAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.pumpWidget(_wrap(appModel));
      await tester.pump();

      expect(
        find.byKey(const ValueKey<String>('dict_browse_mode_browse')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('dict_browse_wide_view')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('dict_lookup_wide_view')),
        findsOneWidget,
      );
    });

    testWidgets('窄屏隐藏「翻阅」按钮，即使偏好为 browse 仍渲染查词页', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 860);
      addTearDown(tester.view.reset);
      final _BrowseModeAppModel appModel = _BrowseModeAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      await appModel.prefsRepo.setDictBrowseOpenMode(DictionaryPageMode.browse);
      await tester.pumpWidget(_wrap(appModel));
      await tester.pump();

      expect(
        find.byKey(const ValueKey<String>('home_dictionary_browse_button')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('dict_browse_compact_list_page')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('home_dictionary_search_field')),
        findsOneWidget,
      );
    });
  }, skip: kDictBrowseFeatureEnabled);

  group('翻阅启用时', () {
    testWidgets('宽屏：页头模式开关切到翻阅换成三栏，带上搜索词，切回查词', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(tester.view.reset);
      final _BrowseModeAppModel appModel = _BrowseModeAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.pumpWidget(_wrap(appModel));
      await tester.pump();

      final Finder field = find.byKey(
        const ValueKey<String>('home_dictionary_search_field'),
      );
      await tester.enterText(field, 'きく');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();

      expect(
        find.byKey(const ValueKey<String>('dict_browse_mode_browse')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('home_dictionary_browse_button')),
        findsNothing,
        reason: '宽屏不画窄屏的「翻阅」',
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('dict_browse_mode_browse')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        find.byKey(const ValueKey<String>('dict_browse_wide')),
        findsOneWidget,
      );
      expect(DictBrowseSession.lastWideMode, DictionaryPageMode.browse);
      final Finder browseField = find.byKey(
        const ValueKey<String>('dict_browse_search_field'),
      );
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: browseField,
                matching: find.byType(EditableText),
              ),
            )
            .controller
            .text,
        'きく',
        reason: '切到翻阅时把当前词带过去',
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('dict_browse_mode_lookup')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      // 翻阅层保活、只藏起来：点不到；查词层回到可点。
      expect(
        find
            .byKey(const ValueKey<String>('dict_browse_search_field'))
            .hitTestable(),
        findsNothing,
      );
      expect(field.hitTestable(), findsOneWidget);
      expect(DictBrowseSession.lastWideMode, DictionaryPageMode.lookup);
    });

    testWidgets('M1：宽屏在过渡时长内来回切换，不出现重复的 GlobalKey', (
      WidgetTester tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(tester.view.reset);
      final _BrowseModeAppModel appModel = _BrowseModeAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.pumpWidget(_wrap(appModel));
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey<String>('home_dictionary_search_field')),
        'きく',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      final Finder toBrowse = find.byKey(
        const ValueKey<String>('dict_browse_mode_browse'),
      );
      final Finder toLookup = find.byKey(
        const ValueKey<String>('dict_browse_mode_lookup'),
      );
      for (int i = 0; i < 3; i++) {
        await tester.tap(toBrowse);
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull, reason: 'browse #$i');
        await tester.tap(toLookup);
        await tester.pump(const Duration(milliseconds: 80));
        expect(tester.takeException(), isNull, reason: 'lookup #$i');
      }
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.takeException(), isNull);
      expect(DictBrowseSession.lastWideMode, DictionaryPageMode.lookup);
      expect(
        find.byKey(const ValueKey<String>('dict_lookup_wide_view')),
        findsOneWidget,
      );
    });

    testWidgets('M2：窄屏翻阅中转成宽屏，推入层清零、宽屏接着翻阅', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 860);
      addTearDown(tester.view.reset);
      final _BrowseModeAppModel appModel = _BrowseModeAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.pumpWidget(_wrap(appModel));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('home_dictionary_browse_button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        find.byKey(const ValueKey<String>('dict_browse_compact_list_page')),
        findsOneWidget,
      );

      tester.view.physicalSize = const Size(1400, 900);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(DictBrowseSession.lastWideMode, DictionaryPageMode.browse);
      expect(
        find.byKey(const ValueKey<String>('dict_browse_wide')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('dict_browse_compact_list_page')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('宽屏翻阅中拉窄窗口，接着翻阅；退回查词后再拉宽不跳回翻阅', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(tester.view.reset);
      final _BrowseModeAppModel appModel = _BrowseModeAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.pumpWidget(_wrap(appModel));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('dict_browse_mode_browse')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      final Finder list = find.byKey(
        const ValueKey<String>('dict_browse_compact_list_page'),
      );

      tester.view.physicalSize = const Size(400, 860);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(list, findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(list, findsNothing);
      tester.view.physicalSize = const Size(1400, 900);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(DictBrowseSession.lastWideMode, DictionaryPageMode.lookup);
      expect(tester.takeException(), isNull);
    });

    testWidgets('窄屏：默认打开翻阅时直接以候选页为根', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 860);
      addTearDown(tester.view.reset);
      final _BrowseModeAppModel appModel = _BrowseModeAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.runAsync(
        () =>
            appModel.prefsRepo.setDictBrowseOpenMode(DictionaryPageMode.browse),
      );
      await tester.pumpWidget(_wrap(appModel));
      await tester.pump();
      expect(
        tester
            .widget<DictBrowseCompactFlow>(find.byType(DictBrowseCompactFlow))
            .browseRoot,
        isTrue,
      );
      expect(
        find.byKey(const ValueKey<String>('dict_browse_compact_list_page')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('home_dictionary_browse_button')),
        findsNothing,
      );
    });

    testWidgets('窄屏：没有模式开关，「翻阅」推入候选页，系统返回退回查词', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 860);
      addTearDown(tester.view.reset);
      final _BrowseModeAppModel appModel = _BrowseModeAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.pumpWidget(_wrap(appModel));
      await tester.pump();

      expect(
        find.byKey(const ValueKey<String>('dict_browse_mode_browse')),
        findsNothing,
      );
      final Finder browse = find.byKey(
        const ValueKey<String>('home_dictionary_browse_button'),
      );
      expect(browse, findsOneWidget);
      await tester.tap(browse);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        find.byKey(const ValueKey<String>('dict_browse_compact_list_page')),
        findsOneWidget,
      );

      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        find.byKey(const ValueKey<String>('dict_browse_compact_list_page')),
        findsNothing,
      );
      expect(browse, findsOneWidget);
    });

    testWidgets('窄屏：输入了内容后输入框占这一行一半以上，清空后收起的按钮回来', (WidgetTester tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 860);
      addTearDown(tester.view.reset);
      final _BrowseModeAppModel appModel = _BrowseModeAppModel();
      await ensureMemoryPrefs(appModel, tester: tester);
      await tester.pumpWidget(_wrap(appModel));
      await tester.pump();
      final Finder manage = find.byKey(
        const ValueKey<String>('home_dictionary_manage_button'),
      );
      final Finder input = find.descendant(
        of: find.byKey(const ValueKey<String>('home_dictionary_search_field')),
        matching: find.byType(EditableText),
      );
      expect(manage, findsOneWidget);

      await tester.enterText(input, 'take advantage');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(manage, findsNothing);
      // 一行可用宽度 = 390 减两侧页边距。
      const double half = (390 - 2 * 16) / 2;
      expect(tester.getSize(input).width, greaterThan(half));
      expect(
        find.byKey(const ValueKey<String>('home_dictionary_browse_button')),
        findsOneWidget,
      );

      // 软键盘弹出：「收起键盘」顶替「翻阅」，输入框不变窄。
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        find.byKey(
          const ValueKey<String>('home_dictionary_hide_keyboard_button'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('home_dictionary_browse_button')),
        findsNothing,
      );
      expect(tester.getSize(input).width, greaterThan(half));
      tester.view.viewInsets = FakeViewPadding.zero;

      await tester.enterText(input, '');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(manage, findsOneWidget);
    });
  }, skip: !kDictBrowseFeatureEnabled);
}
