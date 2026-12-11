import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/popup_dictionary_page.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';
import '../helpers/fake_dictionary_lookup.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

/// 反馈 K9YPrjtZE1：Android 平板（668×1070 逻辑像素）上 app 外查词浮卡近乎全屏。
/// 根因：`PopupDictionaryPage` 卡片高度写死 `(可用高) × 0.72` 且固定，不读「最大高度」
/// 设置；宽读 app 内 popupMaxWidth 而非 overlayLookupEffectiveSize。
class _SizedPopupAppModel extends AppModel {
  _SizedPopupAppModel({this.overlaySize, this.uiScale = 1.0})
    : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    wireMemoryHost(this, _testHost);
  }

  @override
  void wireThemeForTesting(ThemeNotifier theme) => super.wireThemeForTesting(
    theme is _SizedPopupAppModelTheme
        ? theme
        : (_SizedPopupAppModelTheme(theme, this)..onPreferencesLoaded()),
  );

  /// 非 null 时模拟「用户设了 app 外最大宽高」；null 读偏好里的默认值。
  final LookupSize? overlaySize;

  /// 模拟「界面大小」（平板竖屏自动约 1.11，用户可手动调大）。
  final double uiScale;

  @override
  LookupSize get overlayLookupEffectiveSize =>
      overlaySize ?? super.overlayLookupEffectiveSize;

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
        prefsRepo is _SizedPopupAppModelPrefs
            ? prefsRepo
            : _SizedPopupAppModelPrefs(prefsRepo),
      );
}

/// [_SizedPopupAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _SizedPopupAppModelPrefs extends PreferencesRepository {
  _SizedPopupAppModelPrefs(super.base) : super.sharing();

  @override
  bool get lowMemoryMode => false;

  @override
  double get dictionaryFontSize => 16;
}

/// [_SizedPopupAppModel] 覆写的 [ThemeNotifier] 成员。
class _SizedPopupAppModelTheme extends ThemeNotifier {
  _SizedPopupAppModelTheme(super.base, this._app) : super.sharing();

  final _SizedPopupAppModel _app;

  @override
  double get appUiScale => _app.uiScale;
}

Widget _wrap(AppModel appModel, Widget home) {
  return ProviderScope(
    overrides: <Override>[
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

Future<Size> _pumpCard(
  WidgetTester tester, {
  required Size logicalScreen,
  LookupSize? overlaySize,
  double uiScale = 1.0,
  Rect? anchorRect,
  bool autoSearchOnOpen = false,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = logicalScreen;
  addTearDown(tester.view.reset);
  final _SizedPopupAppModel hostApp = _SizedPopupAppModel(
    overlaySize: overlaySize,
    uiScale: uiScale,
  );
  await ensureMemoryPrefs(hostApp, tester: tester);
  await tester.pumpWidget(
    _wrap(
      hostApp,
      PopupDictionaryPage(
        lookupEventSource: SrsLookupSource.global,
        searchTerm: 'neko',
        autoSearchOnOpen: autoSearchOnOpen,
        anchorRect: anchorRect,
      ),
    ),
  );
  await tester.pump();
  // 自动查词（假词典立即返回空结果）要再走几帧才落成「未找到」空态。
  if (autoSearchOnOpen) {
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }
  // 外层浮卡是树里第一个 FushiPopupSurface（层内面板在它之下）。
  return tester.getSize(find.byType(FushiPopupSurface).first);
}

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

void main() {
  setUp(() async => _testHost = await openMemoryHost());
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  group('resolveExternalPopupCardBounds', () {
    test('tablet portrait: capped by the max size setting, not 72% of '
        'the screen', () {
      final LookupSize bounds = resolveExternalPopupCardBounds(
        availableWidth: 652,
        availableHeight: 1054,
        maxSize: const LookupSize(480, 480),
        uiScale: 1.0,
      );
      expect(bounds, const LookupSize(480, 480));
    });

    test('MANKlxTTpV phone landscape: the card leaves the other app visible '
        'sideways, so its height may use the full available height', () {
      final LookupSize bounds = resolveExternalPopupCardBounds(
        availableWidth: 834,
        availableHeight: 376,
        maxSize: const LookupSize(480, 480),
        uiScale: 1.0,
      );
      expect(bounds.width, 480);
      expect(bounds.height, 376);
    });

    test('MANKlxTTpV landscape: a near full-width card still keeps the '
        'vertical ceiling', () {
      final LookupSize bounds = resolveExternalPopupCardBounds(
        availableWidth: 834,
        availableHeight: 376,
        maxSize: const LookupSize(2000, 1600),
        uiScale: 1.0,
      );
      expect(bounds.width, 834);
      expect(bounds.height, 376 * kExternalPopupMaxCoverFraction);
    });

    test('MANKlxTTpV tablet portrait: a narrow card already reveals the other '
        'app sideways, so a tall max height setting is honoured', () {
      final LookupSize bounds = resolveExternalPopupCardBounds(
        availableWidth: 788,
        availableHeight: 1054,
        maxSize: const LookupSize(480, 1000),
        uiScale: 1.0,
      );
      expect(bounds.width, 480);
      expect(bounds.height, 1000);
    });

    test('tablet portrait: a near full-width card keeps the 72% ceiling even '
        'with a tall max height setting', () {
      final LookupSize bounds = resolveExternalPopupCardBounds(
        availableWidth: 652,
        availableHeight: 1054,
        maxSize: const LookupSize(640, 1600),
        uiScale: 1.0,
      );
      expect(bounds.width, 640);
      expect(bounds.height, 1054 * kExternalPopupMaxCoverFraction);
    });

    test('narrow phone: width falls back to the available width', () {
      final LookupSize bounds = resolveExternalPopupCardBounds(
        availableWidth: 344,
        availableHeight: 800,
        maxSize: const LookupSize(480, 1600),
        uiScale: 1.0,
      );
      expect(bounds.width, 344);
      expect(bounds.height, 800 * kExternalPopupMaxCoverFraction);
    });

    test('UI scale multiplies the base setting before the space cap', () {
      final LookupSize bounds = resolveExternalPopupCardBounds(
        availableWidth: 652,
        availableHeight: 1054,
        maxSize: const LookupSize(480, 480),
        uiScale: 1.25,
      );
      expect(bounds, const LookupSize(600, 600));
    });

    test('UI scale never pushes past the available space', () {
      final LookupSize bounds = resolveExternalPopupCardBounds(
        availableWidth: 500,
        availableHeight: 600,
        maxSize: const LookupSize(480, 480),
        uiScale: 1.5,
      );
      expect(bounds.width, 500);
      expect(bounds.height, 600 * kExternalPopupMaxCoverFraction);
    });
  });

  group('resolveExternalPopupCardHeight', () {
    test('unmeasured (null) takes the bound', () {
      expect(
        resolveExternalPopupCardHeight(maxHeight: 480, fitHeight: null),
        480,
      );
    });
    test('short content shrinks the shell', () {
      expect(
        resolveExternalPopupCardHeight(maxHeight: 480, fitHeight: 260),
        260,
      );
    });
    test('tall content never exceeds the bound', () {
      expect(
        resolveExternalPopupCardHeight(maxHeight: 480, fitHeight: 900),
        480,
      );
    });
  });

  testWidgets('K9YPrjtZE1: tablet card is bounded by the default max size, '
      'not ~72% of the screen height', (WidgetTester tester) async {
    final Size card = await _pumpCard(
      tester,
      logicalScreen: const Size(668, 1070),
    );
    expect(card.width, kLookupPopupDefaultWidth);
    expect(card.height, kLookupPopupDefaultHeight);
  });

  testWidgets('K9YPrjtZE1: tablet card follows the overlay max size setting', (
    WidgetTester tester,
  ) async {
    final Size card = await _pumpCard(
      tester,
      logicalScreen: const Size(668, 1070),
      overlaySize: const LookupSize(360, 320),
    );
    expect(card, const Size(360, 320));
  });

  testWidgets('phone portrait never gets larger than before the fix', (
    WidgetTester tester,
  ) async {
    const Size screen = Size(392, 850);
    final Size card = await _pumpCard(tester, logicalScreen: screen);
    expect(card.width, lessThanOrEqualTo(screen.width));
    expect(card.height, kLookupPopupDefaultHeight);
    expect(
      card.height,
      lessThanOrEqualTo(screen.height * kExternalPopupMaxCoverFraction),
    );
  });

  testWidgets('MANKlxTTpV: phone landscape card fills the available height '
      'instead of the old 72% ceiling', (WidgetTester tester) async {
    const Size screen = Size(850, 392);
    final Size card = await _pumpCard(tester, logicalScreen: screen);
    expect(card.width, kLookupPopupDefaultWidth);
    // 仍受设置（480）与可用高度（屏高减上下 gap）约束，但不再被压到 72%。
    expect(card.height, lessThan(kLookupPopupDefaultHeight));
    expect(
      card.height,
      greaterThan(screen.height * kExternalPopupMaxCoverFraction),
    );
    expect(card.height, lessThan(screen.height));
  });

  group('UI scale (界面大小) multiplies the base max size', () {
    testWidgets('tablet: the setting is scaled like the in-app popup', (
      WidgetTester tester,
    ) async {
      final Size card = await _pumpCard(
        tester,
        logicalScreen: const Size(668, 1070),
        overlaySize: const LookupSize(360, 320),
        uiScale: 1.25,
      );
      expect(card, const Size(450, 400));
    });

    testWidgets('empty ("not found") shell height is scaled too', (
      WidgetTester tester,
    ) async {
      final Size card = await _pumpCard(
        tester,
        logicalScreen: const Size(668, 1070),
        overlaySize: const LookupSize(480, 480),
        uiScale: 1.25,
        autoSearchOnOpen: true,
      );
      expect(card.height, kLookupPopupEmptyHeight * 1.25);
    });
  });

  group('anchored card (floating ball / floating subtitle tap)', () {
    const Rect anchor = Rect.fromLTWH(300, 200, 20, 20);

    testWidgets('tablet: default max size, not ~72% of the screen', (
      WidgetTester tester,
    ) async {
      final Size card = await _pumpCard(
        tester,
        logicalScreen: const Size(668, 1070),
        anchorRect: anchor,
      );
      expect(
        card,
        const Size(kLookupPopupDefaultWidth, kLookupPopupDefaultHeight),
      );
    });

    testWidgets('tablet: follows the overlay max size setting', (
      WidgetTester tester,
    ) async {
      final Size card = await _pumpCard(
        tester,
        logicalScreen: const Size(668, 1070),
        overlaySize: const LookupSize(360, 320),
        anchorRect: anchor,
      );
      expect(card, const Size(360, 320));
    });

    testWidgets('tablet: UI scale multiplies the setting', (
      WidgetTester tester,
    ) async {
      final Size card = await _pumpCard(
        tester,
        logicalScreen: const Size(668, 1070),
        overlaySize: const LookupSize(360, 320),
        uiScale: 1.25,
        anchorRect: anchor,
      );
      expect(card, const Size(450, 400));
    });

    testWidgets('phone landscape stays on screen', (WidgetTester tester) async {
      const Size screen = Size(850, 392);
      final Size card = await _pumpCard(
        tester,
        logicalScreen: screen,
        anchorRect: const Rect.fromLTWH(400, 40, 20, 20),
      );
      expect(card.width, kLookupPopupDefaultWidth);
      expect(card.height, lessThan(screen.height));
    });
  });
}
