import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/pages/implementations/popup_dictionary_page.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/clipboard_lookup_text_panel.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/shaped_lookup_text.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart'
    show FushiDividerControl;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/lookup_query.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_engine/srs/srs_lookup_events.dart';

import '../helpers/test_platform_services.dart';
import '../helpers/popup_mining_target_overrides.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/noop_search_history.dart';
import '../helpers/shaped_lookup_text_test_helpers.dart';
import '../helpers/fake_dictionary_lookup.dart';

/// BUG-3225 同一 PR 的顶部区域 M3E 化（app 外查词窗 popup_dictionary_page）：
/// - MD3：关闭钮并进搜索栏同一枚 tonal 胶囊（仍在横滑包装之外、点它直接关）、
///   顶栏与源文本条之间不画硬分隔线、源文本条命中高亮走 primaryContainer；
///   移动端整卡是投影托起的浮动表面、不画发丝描边，桌面仍画描边（窗边裁投影）。
/// - Apple 设计系统：维持原布局（独立 × + 搜索胶囊 + 分隔线）。
class _TopBarAppModel extends AppModel {
  _TopBarAppModel() : super(testPlatformServices()) {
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
  }) async {
    return DictionarySearchResult(searchTerm: query.rawTerm);
  }

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _TopBarAppModelPrefs
            ? prefsRepo
            : _TopBarAppModelPrefs(prefsRepo),
      );
}

/// [_TopBarAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _TopBarAppModelPrefs extends PreferencesRepository {
  _TopBarAppModelPrefs(super.base) : super.sharing();

  @override
  double get popupMaxWidth => 400;
}

ThemeData _theme({
  bool glass = false,
  TargetPlatform platform = TargetPlatform.android,
}) {
  return buildFushiThemeData(
    scheme: ColorScheme.fromSeed(seedColor: const Color(0xFF8B6F2F)),
    textTheme: Typography.material2021().black,
    glass: glass ? FushiGlassMaterial.premium : FushiGlassMaterial.off,
    glassDesign: glass,
  ).copyWith(platform: platform);
}

Future<void> _pump(
  WidgetTester tester, {
  required ThemeData theme,
  VoidCallback? onClose,
}) async {
  final _TopBarAppModel appModel = _TopBarAppModel();
  await ensureMemoryPrefs(appModel, tester: tester);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appProvider.overrideWith((ref) => appModel),
        ...popupMiningTargetTestOverrides(),
      ],
      child: TranslationProvider(
        child: MaterialApp(
          theme: theme,
          navigatorKey: appModel.navigatorKey,
          home: PopupDictionaryPage(
            lookupEventSource: SrsLookupSource.global,
            searchTerm: 'こもってますね',
            closeInApp: onClose ?? () {},
            autoSearchOnOpen: false,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

const ValueKey<String> _toolbarKey = ValueKey<String>(
  'popup_dictionary_search_toolbar',
);
const ValueKey<String> _closeKey = ValueKey<String>(
  'popup_dictionary_close_button',
);

/// 页面整卡（standaloneWindow 的那块 FushiPopupSurface）。
FushiPopupSurface _outerCard(WidgetTester tester) => tester
    .widgetList<FushiPopupSurface>(find.byType(FushiPopupSurface))
    .firstWhere((FushiPopupSurface s) => s.standaloneWindow);

/// 每条用例一份「初始化完成后」的宿主资源（`setUp` 里开）：页面只在初始化完成后
/// 可达，测试按生产同一组接线显式接上（[wireMemoryHost]）。
late MemoryHost _testHost;

void main() {
  setUp(() async => _testHost = await openMemoryHost());
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  testWidgets('MD3: close sits inside the search pill and still closes', (
    WidgetTester tester,
  ) async {
    bool closed = false;
    await _pump(tester, theme: _theme(), onClose: () => closed = true);

    expect(find.byKey(_toolbarKey), findsOneWidget);
    final Finder close = find.byKey(_closeKey);
    expect(
      find.descendant(of: find.byKey(_toolbarKey), matching: close),
      findsOneWidget,
      reason: '× 必须与搜索框同处一枚胶囊',
    );
    expect(
      find.ancestor(of: close, matching: find.byType(FushiPressScale)),
      findsOneWidget,
      reason: '关闭钮带按压弹簧',
    );
    // 搜索输入 / 搜索按钮都还在同一胶囊里（输入、粘贴、搜索不退化）。
    expect(
      find.descendant(
        of: find.byKey(_toolbarKey),
        matching: find.byKey(
          const ValueKey<String>('popup_dictionary_search_field'),
        ),
      ),
      findsOneWidget,
    );

    await tester.tap(close);
    await tester.pump();
    expect(closed, isTrue);
  });

  testWidgets('MD3: no hard divider, tonal source highlight, floating card', (
    WidgetTester tester,
  ) async {
    await _pump(tester, theme: _theme());

    expect(
      find.descendant(
        of: find.byType(PopupDictionaryPage),
        matching: find.byType(FushiDividerControl),
      ),
      findsNothing,
      reason: '顶栏与正文之间用间距与层级区分，不画硬分隔线',
    );
    expect(
      SourceLookupTextPanel.tonalHighlightOf(
        tester.element(find.byType(SourceLookupTextPanel)),
      ),
      isTrue,
    );

    final FushiPopupSurface card = _outerCard(tester);
    expect(card.showBorder, isFalse, reason: '移动端 M3E 浮动表面靠投影托起');
    expect(card.elevation, greaterThan(0));
  });

  testWidgets('MD3 desktop keeps the outline (shadow is clipped at window)', (
    WidgetTester tester,
  ) async {
    await _pump(tester, theme: _theme(platform: TargetPlatform.windows));
    expect(_outerCard(tester).showBorder, isTrue);
    // 顶部区域的 M3E 形态与平台无关。
    expect(find.byKey(_toolbarKey), findsOneWidget);
  });

  // BUG-3731：「制卡目标」切换此前只交给层顶栏，基础层的层顶栏整条不画（没有
  // header / 关闭 / 返回 / 历史），应用外查词窗里永远看不到这颗按钮。
  testWidgets('MD3: mining target switch sits in the search pill, once', (
    WidgetTester tester,
  ) async {
    await _pump(tester, theme: _theme());
    const ValueKey<String> target = ValueKey<String>('popup_mining_target');
    expect(find.byKey(target), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(_toolbarKey),
        matching: find.byKey(target),
      ),
      findsOneWidget,
    );
  });

  testWidgets('Apple design also shows the mining target switch', (
    WidgetTester tester,
  ) async {
    await _pump(tester, theme: _theme(glass: true));
    expect(
      find.byKey(const ValueKey<String>('popup_mining_target')),
      findsOneWidget,
    );
  });

  testWidgets('Apple design keeps its own header layout', (
    WidgetTester tester,
  ) async {
    await _pump(tester, theme: _theme(glass: true));

    expect(find.byKey(_toolbarKey), findsNothing);
    expect(find.byKey(_closeKey), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(PopupDictionaryPage),
        matching: find.byType(FushiDividerControl),
      ),
      findsOneWidget,
    );
    expect(
      SourceLookupTextPanel.tonalHighlightOf(
        tester.element(find.byType(SourceLookupTextPanel)),
      ),
      isFalse,
    );
    expect(_outerCard(tester).showBorder, isTrue);
  });

  testWidgets('tonal source highlight paints primaryContainer under '
      'onPrimaryContainer glyphs', (WidgetTester tester) async {
    final ThemeData theme = _theme();
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: SourceLookupTextPanel(
            text: 'こもる',
            onLookup: (_, __, ___) {},
            highlight: const SourceLookupHighlight(start: 0, length: 2),
          ),
        ),
      ),
    );
    final RenderShapedParagraphDecoration decoration = tester
        .renderObject<RenderShapedParagraphDecoration>(
          find.byType(ShapedParagraphDecoration),
        );
    expect(decoration.highlight?.color, theme.colorScheme.primaryContainer);
    expect(
      (decoration.highlight?.utf16Start, decoration.highlight?.utf16End),
      (0, 2),
      reason: '底色只垫命中的「こも」',
    );
    expect(
      shapedGraphemeStyle(tester, 'こ').color,
      theme.colorScheme.onPrimaryContainer,
    );
    expect(
      shapedGraphemeStyle(tester, 'る').color,
      theme.colorScheme.onSurface,
      reason: '命中段外的字保持正文色',
    );
  });
}
