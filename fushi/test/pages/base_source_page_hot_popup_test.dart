import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/after_mining_popup_action.dart';
import 'package:fushi/src/mining/mine_settlement.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/base_source_page.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/fake_dictionary_lookup.dart';

class HotPopupTestAppModel extends AppModel {
  HotPopupTestAppModel({this.lowMemory = false})
    : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _HotPopupTestAppModelTheme();
  }

  final bool lowMemory;

  @override
  int get maximumTerms => 10;

  @override
  List<String> get enabledAudioSources => const <String>[];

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
        prefsRepo is _HotPopupTestAppModelPrefs
            ? prefsRepo
            : _HotPopupTestAppModelPrefs(prefsRepo, this),
      );
}

/// [HotPopupTestAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _HotPopupTestAppModelPrefs extends PreferencesRepository {
  _HotPopupTestAppModelPrefs(super.base, this._app) : super.sharing();

  final HotPopupTestAppModel _app;

  @override
  double get popupMaxWidth => 360;

  @override
  double get dictionaryFontSize => 16;

  @override
  double get popupMaxHeight => 360;

  // TODO-108: popupBottomDocked 读 prefsRepo（本 fake 未 wire），与现有
  // popupMaxWidth/Height 同属弹窗布局路径，照例覆写避免 prefsRepo 空指针。
  @override
  bool get popupBottomDocked => false;

  @override
  bool get lowMemoryMode => _app.lowMemory;
}

/// [HotPopupTestAppModel] 覆写的 [ThemeNotifier] 成员。
class _HotPopupTestAppModelTheme extends Fake implements ThemeNotifier {
  // 该 fake 不跑 initialise()，themeNotifier 是未初始化的 late；弹窗盒子尺寸现在
  // 会乘 appUiScale（base_source_page），故覆写成默认 1.0，避免 LateInitError。
  @override
  double get appUiScale => 1.0;
}

class HotPopupHostPage extends BaseSourcePage {
  const HotPopupHostPage({super.key}) : super(item: null);

  @override
  BaseSourcePageState<HotPopupHostPage> createState() =>
      HotPopupHostPageState();
}

class HotPopupHostPageState extends BaseSourcePageState<HotPopupHostPage> {
  @override
  SrsLookupSource get lookupEventSource => SrsLookupSource.other;

  // 测试宿主不属于任何功能模块：停靠与制卡后行为都听查词那一行。
  @override
  ModuleId? get lookupHostModule => null;

  // 测试宿主不因查词暂停播放，没有暂停标记可撤。
  @override
  void dropLookupPauseMark() {}

  int backgroundTapCount = 0;

  Future<void> search(String term) {
    return searchDictionaryResult(
      searchTerm: term,
      selectionRect: const Rect.fromLTWH(40, 40, 8, 8),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => backgroundTapCount++,
            child: const SizedBox.expand(),
          ),
        ),
        buildDictionary(),
      ],
    );
  }
}

Widget buildHotPopupTestApp({
  required AppModel appModel,
  required GlobalKey<HotPopupHostPageState> hostKey,
}) {
  return ProviderScope(
    overrides: [
      appProvider.overrideWith((ref) => appModel),
      ...popupMiningTargetTestOverrides(),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        builder: (context, child) => child ?? const SizedBox.shrink(),
        home: Scaffold(body: HotPopupHostPage(key: hostKey)),
      ),
    ),
  );
}

void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  testWidgets('top-level popup is hidden and reused after close', (
    WidgetTester tester,
  ) async {
    final appModel = HotPopupTestAppModel();
    await ensureMemoryPrefs(appModel, tester: tester);
    final hostKey = GlobalKey<HotPopupHostPageState>();

    await tester.pumpWidget(
      buildHotPopupTestApp(appModel: appModel, hostKey: hostKey),
    );

    await hostKey.currentState!.search('first');
    await tester.pump();

    expect(find.byType(DictionaryPopupLayer), findsOneWidget);

    final DictionaryPopupLayer firstLayer = tester.widget(
      find.byType(DictionaryPopupLayer),
    );

    hostKey.currentState!.clearDictionaryResult();
    await tester.pump();

    expect(find.byType(DictionaryPopupLayer), findsOneWidget);
    expect(hostKey.currentState!.dictionaryPopupShown, isFalse);

    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    expect(hostKey.currentState!.backgroundTapCount, 1);

    await hostKey.currentState!.search('second');
    await tester.pump();

    expect(find.byType(DictionaryPopupLayer), findsOneWidget);
    expect(hostKey.currentState!.dictionaryPopupShown, isTrue);

    final DictionaryPopupLayer secondLayer = tester.widget(
      find.byType(DictionaryPopupLayer),
    );
    expect(secondLayer.webViewKey, same(firstLayer.webViewKey));
  });

  // BUG-6908：制卡在途时关掉弹窗查了下一个词，落地不能关掉新弹窗。
  for (final bool lowMemory in <bool>[false, true]) {
    testWidgets('a card landing after the next lookup keeps its popup open '
        '(low memory: $lowMemory)', (WidgetTester tester) async {
      await tester.runAsync(
        () => ReaderFushiSource.instance.setAfterMiningPopupAction(
          ModuleId.lookup,
          AfterMiningPopupAction.close,
        ),
      );
      final appModel = HotPopupTestAppModel(lowMemory: lowMemory);
      await ensureMemoryPrefs(appModel, tester: tester);
      final hostKey = GlobalKey<HotPopupHostPageState>();
      await tester.pumpWidget(
        buildHotPopupTestApp(appModel: appModel, hostKey: hostKey),
      );
      PendingMine startMine() => tester
          .widget<DictionaryPopupLayer>(find.byType(DictionaryPopupLayer))
          .mineSettlement!
          .begin();

      await hostKey.currentState!.search('first');
      await tester.pump();
      final PendingMine first = startMine();

      hostKey.currentState!.clearDictionaryResult();
      await tester.pump();
      await hostKey.currentState!.search('second');
      await tester.pump();

      first.settleAccepted();
      await tester.pump();
      expect(hostKey.currentState!.dictionaryPopupShown, isTrue);

      startMine().settleAccepted();
      await tester.pump();
      expect(hostKey.currentState!.dictionaryPopupShown, isFalse);
    });
  }

  testWidgets('low memory mode disposes top-level popup on close', (
    WidgetTester tester,
  ) async {
    final appModel = HotPopupTestAppModel(lowMemory: true);
    await ensureMemoryPrefs(appModel, tester: tester);
    final hostKey = GlobalKey<HotPopupHostPageState>();

    await tester.pumpWidget(
      buildHotPopupTestApp(appModel: appModel, hostKey: hostKey),
    );

    await hostKey.currentState!.search('first');
    await tester.pump();

    expect(find.byType(DictionaryPopupLayer), findsOneWidget);

    hostKey.currentState!.clearDictionaryResult();
    await tester.pump();

    expect(find.byType(DictionaryPopupLayer), findsNothing);
    expect(hostKey.currentState!.dictionaryPopupShown, isFalse);
  });
}
