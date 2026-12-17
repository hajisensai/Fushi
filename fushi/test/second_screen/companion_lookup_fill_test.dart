import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/popup_dictionary_page.dart';
import 'package:fushi/src/second_screen/companion/companion_protocol.dart';
import 'package:fushi/src/second_screen/panel/companion/companion_lookup_controller.dart';
import 'package:fushi/src/second_screen/panel/companion/companion_lookup_tab.dart';
import 'package:fushi/src/second_screen/panel/companion/companion_panel_session.dart';
import 'package:fushi/src/second_screen/panel/companion/companion_shell.dart';
import 'package:fushi/src/utils/adaptive/legacy_design_compat.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/test_platform_services.dart';
import 'companion_panel_harness.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';
import '../helpers/fake_dictionary_lookup.dart';

/// An AppModel that answers lookups with nothing (no dictionaries / I/O).
class _LookupAppModel extends AppModel {
  _LookupAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    wireMemoryHost(this, _testHost);
  }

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
  }) async => DictionarySearchResult(searchTerm: query.rawTerm);

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _LookupAppModelPrefs
            ? prefsRepo
            : _LookupAppModelPrefs(prefsRepo),
      );
}

/// [_LookupAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _LookupAppModelPrefs extends PreferencesRepository {
  _LookupAppModelPrefs(super.base) : super.sharing();

  @override
  double get popupMaxWidth => 400;
}

/// The real popup page in its embedded (companion) form, as
/// [buildCompanionPopupDictionary] builds it once the AppModel is up.
Widget _embeddedPage(
  BuildContext context,
  CompanionLookupEntry entry,
  int generation,
  CompanionLookupController controller,
) => PopupDictionaryPage(
  lookupEventSource: SrsLookupSource.global,
  searchTerm: entry.text,
  searchGeneration: generation,
  closeInApp: controller.close,
  showSearchBar: false,
  embedded: true,
  autoSearchOnOpen: false,
);

/// The page's card (the standalone-window surface).
Finder get _card => find.byWidgetPredicate(
  (Widget w) => w is FushiPopupSurface && w.standaloneWindow,
);

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

void main() {
  setUp(() async => _testHost = await openMemoryHost());
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  testWidgets('the embedded dictionary card fills the Lookup tab down to the '
      'bottom bar on the ~470x540 dp bottom screen', (
    WidgetTester tester,
  ) async {
    final RecordingCompanionSession rec = RecordingCompanionSession();
    final _LookupAppModel appModel = _LookupAppModel();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(470, 540);
    addTearDown(tester.view.reset);
    rec.push(
      const CompanionSummaryMessage(
        CompanionDailySummary(dayKey: '2026-11-08'),
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          companionPanelSessionProvider.overrideWith((Ref ref) => rec.session),
          appProvider.overrideWith((Ref ref) => appModel),
          ...popupMiningTargetTestOverrides(),
        ],
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: appModel.navigatorKey,
            builder: (BuildContext context, Widget? child) =>
                LegacyDesignCompatibility(
                  child: FushiGlassScope(child: child!),
                ),
            home: const CompanionShell(
              lookupTab: CompanionLookupTab(dictionaryBuilder: _embeddedPage),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    rec.push(const CompanionLookupMessage(text: '猫'));
    await tester.pumpAndSettle();

    expect(_card, findsOneWidget);
    final Rect card = tester.getRect(_card);
    // Top of the bottom bar's first destination: the tab body ends above it
    // (the shell extends its body under the bar and reports the bar height as
    // bottom padding).
    final double barTop = tester
        .getRect(companionButton(t.second_screen_tab_now))
        .top;
    final double gapBelowCard = barTop - card.bottom;
    expect(
      card.bottom,
      lessThanOrEqualTo(barTop),
      reason: 'the card must not run under the bottom bar',
    );
    expect(
      gapBelowCard,
      lessThan(40),
      reason:
          'the card must reach down to the bottom bar (was ~55 % of the '
          'tab: the bar padding was applied twice), gap $gapBelowCard',
    );
    expect(card.height, greaterThan(540 * 0.6));
  });
  testWidgets('the floating popup window keeps its own safe area', (
    WidgetTester tester,
  ) async {
    final _LookupAppModel appModel = _LookupAppModel();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appProvider.overrideWith((Ref ref) => appModel),
          ...popupMiningTargetTestOverrides(),
        ],
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: appModel.navigatorKey,
            home: PopupDictionaryPage(
              lookupEventSource: SrsLookupSource.global,
              searchTerm: '猫',
              closeInApp: () {},
              autoSearchOnOpen: false,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.ancestor(of: _card, matching: find.byType(SafeArea)),
      findsWidgets,
    );
  });
}
