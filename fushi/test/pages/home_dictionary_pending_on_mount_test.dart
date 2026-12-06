import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/sync/desktop_lookup_service.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';
import '../helpers/fake_dictionary_lookup.dart';

/// TODO-376 返工回归守卫：桌面悬浮字幕点词 / 深链在词典页挂载前排入的 pending
/// 必须在挂载时被消费。
///
/// reader 路由的 `_lookupFromFloatingLyric` 先把待查词排进
/// [DesktopLookupService.pendingText]（[triggerLookup]），再请主窗切到查词 tab。等
/// [HomeDictionaryPage] 真正挂载时，那次设 pending 的 notify 早已发生（在本页
/// addListener 之前），故必须在**挂载时无条件消费一次已存在的 pending**，否则查词
/// 静默丢失。撤掉 initState 的无条件消费即红。
class _PendingOnMountAppModel extends AppModel {
  _PendingOnMountAppModel() : super(testPlatformServices()) {
    wireMemoryHost(this, _testHost);
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _PendingOnMountAppModelTheme
        ? theme
        : (_PendingOnMountAppModelTheme(theme)..onPreferencesLoaded()),
  );

  final List<String> searchedTerms = <String>[];

  @override
  int get maximumTerms => 10;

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
    searchedTerms.add(query.rawTerm);
    return DictionarySearchResult(searchTerm: query.rawTerm);
  }

  /// 没接库的用例（不开库会话）也读到覆写的词典成员：退到建在永不打开的底库上的覆写版。
  @override
  DictionaryRepository get dictRepo =>
      databaseSessionForTesting == null ? _unwiredDict : super.dictRepo;

  late final _PendingOnMountAppModelDict _unwiredDict =
      _PendingOnMountAppModelDict(unwiredTestDatabase());

  @override
  void wireDatabaseForTesting(
    FushiDatabase db, {
    DictionaryRepository? dictionaryRepository,
  }) => super.wireDatabaseForTesting(
    db,
    dictionaryRepository:
        dictionaryRepository ??
        _PendingOnMountAppModelDict(
          db,
          onHistoryLoaded: notifyListeners,
          isLowMemory: () => prefsRepo.lowMemoryMode,
        ),
  );
}

/// [_PendingOnMountAppModel] 覆写的 [ThemeNotifier] 成员。
class _PendingOnMountAppModelTheme extends ThemeNotifier {
  _PendingOnMountAppModelTheme(super.base) : super.sharing();

  @override
  double get appUiScale => 1.0;
}

/// [_PendingOnMountAppModel] 覆写的 [DictionaryRepository] 成员（接库时注入这一代的库会话，其余照真仓库）。
class _PendingOnMountAppModelDict extends DictionaryRepository {
  _PendingOnMountAppModelDict(
    super.db, {
    super.onHistoryLoaded,
    super.isLowMemory,
  });

  @override
  List<DictionarySearchResult> get dictionaryHistory =>
      <DictionarySearchResult>[];

  @override
  List<Dictionary> get dictionaries => <Dictionary>[
    Dictionary(name: 'Test', formatKey: 'test', order: 0),
  ];
}

Widget _wrap(_PendingOnMountAppModel appModel) {
  return ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((ref) => appModel),
      platformServicesProvider.overrideWithValue(testPlatformServices()),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        navigatorKey: appModel.navigatorKey,
        builder: (BuildContext context, Widget? child) =>
            child ?? const SizedBox.shrink(),
        home: const Scaffold(body: HomeDictionaryPage()),
      ),
    ),
  );
}

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

void main() {
  setUp(() async => _testHost = await openMemoryHost());
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    DesktopLookupService.instance.debugReset();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
    DesktopLookupService.instance.debugReset();
  });

  testWidgets('pending set BEFORE mount is consumed on '
      'mount and searched', (WidgetTester tester) async {
    final _PendingOnMountAppModel appModel = _PendingOnMountAppModel();

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      (MethodCall call) {
        if (call.method == 'isFocused') return Future<bool>.value(true);
        return Future<void>.value();
      },
    );

    // 悬浮字幕点词在切到查词 tab 之前就把待查词排进 pendingText（reader 的
    // _lookupFromFloatingLyric 调 triggerLookup）。此刻 HomeDictionaryPage 尚未挂载。
    DesktopLookupService.instance.triggerLookup(' floatingword ');
    expect(DesktopLookupService.instance.pendingText, 'floatingword');

    // 现在请求切到查词 tab → HomeDictionaryPage 挂载。
    await tester.pumpWidget(_wrap(appModel));
    // 挂载后帧：无条件消费已存在的 pending。
    await tester.pump();
    await tester.pump();

    expect(
      DesktopLookupService.instance.pendingText,
      isNull,
      reason: '挂载时必须消费挂载前已排入的 pending（清空表示已消费）。',
    );
    expect(appModel.searchedTerms, <String>[
      'floatingword',
    ], reason: '默认用户（剪贴板关）点悬浮字幕也必须在查词 tab 真正发起查询。');
  });

  testWidgets('no pending on mount → no spurious search (边界：不乱消费)', (
    WidgetTester tester,
  ) async {
    final _PendingOnMountAppModel appModel = _PendingOnMountAppModel();

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      (MethodCall call) {
        if (call.method == 'isFocused') return Future<bool>.value(true);
        return Future<void>.value();
      },
    );

    await tester.pumpWidget(_wrap(appModel));
    await tester.pump();
    await tester.pump();

    expect(
      appModel.searchedTerms,
      isEmpty,
      reason: '无 pending 时挂载不得发起任何查询（不乱消费）。',
    );
  });
}
