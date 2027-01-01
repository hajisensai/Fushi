import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/utils/components/fushi_deferred_loading.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import 'package:fushi/src/lookup/popup_dictionary_entry.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/fixed_popup_dictionary_entry.dart';

/// BUG-2588：热槽（`keepWebViewWarm`）的 WebView 在**真实空结果**时也必须留在树上。
///
/// 此前 `_buildBody` 对「查过了、没词条」的结果落到 Flutter 占位、把带 GlobalKey 的
/// 热槽 WebView 整个 unmount——视频页 Shift 悬停换词换到一个没词条的字位时，平台线程
/// 就同步走 WebView2 `Close()` + `DestroyWindow`（上一词的 JS 还在飞、WGC 泵还在
/// Tick），用户报整机卡死；且热槽被拆后下一次查词退化为冷建。修后热槽三态（seed 空 /
/// 搜索中 / 真实空）一致挂 WebView，「未找到」以不透明盖板呈现；非热槽层行为不变。
DictionaryPopupLayer _layer({
  required bool keepWebViewWarm,
  required DictionarySearchResult result,
  bool isSearching = false,
}) {
  return DictionaryPopupLayer(
    result: result,
    isSearching: isSearching,
    keepWebViewWarm: keepWebViewWarm,
    webViewKey: GlobalKey<DictionaryPopupWebViewState>(),
    onDismiss: () {},
    onTextSelected: (String _, Rect __, List<Object?> ___, String ____) {},
    onLinkClick: (String _, Rect __) {},
    onMineEntry: (Map<String, String> _) async => const MinePopupResult.told(),
    onDuplicateCheck: (String _, String __, _) async => false,
  );
}

/// [DictionaryPopupWebView.build] 读 appProvider 的几组弹窗注入 getter；本 fake 的
/// prefsRepo 未 wire，照 `dictionary_popup_push_dedup_test.dart` 的清单给常量。
class _WarmSlotAppModel extends AppModel {
  _WarmSlotAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _WarmSlotAppModelTheme();
  }

  @override
  int get maximumTerms => 10;
  @override
  List<String> get enabledAudioSources => const <String>[];
  @override
  List<AudioSourceConfig> get audioSourceConfigs => const <AudioSourceConfig>[];
  @override
  PopupDictionaryEntry createPopupDictionaryEntry() =>
      FixedPopupDictionaryEntry(this);

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _WarmSlotAppModelPrefs
            ? prefsRepo
            : _WarmSlotAppModelPrefs(prefsRepo),
      );

  @override
  late final DictionaryRepository dictRepo = _WarmSlotAppModelDict();
}

/// [_WarmSlotAppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _WarmSlotAppModelPrefs extends PreferencesRepository {
  _WarmSlotAppModelPrefs(super.base) : super.sharing();

  @override
  double get popupMaxWidth => 360;

  @override
  double get popupMaxHeight => 360;

  @override
  bool get popupBottomDocked => false;

  @override
  bool get lowMemoryMode => false;

  @override
  double get dictionaryFontSize => 16;

  @override
  double get popupWheelSpeed => 1.0;

  @override
  bool get popupInstantScroll => false;

  @override
  double get popupInstantScrollWheelStep => 0.5;

  @override
  double get popupInstantScrollTouchStep => 0.25;

  @override
  bool get compactGlossaries => false;

  @override
  bool get dictionaryUnifiedStyle => true;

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
  Map<String, String> get customDictCSS => const <String, String>{};

  @override
  String get globalDictCSS => '';
}

/// [_WarmSlotAppModel] 覆写的 [ThemeNotifier] 成员。
class _WarmSlotAppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

/// [_WarmSlotAppModel] 覆写的 [DictionaryRepository] 成员。
class _WarmSlotAppModelDict extends Fake implements DictionaryRepository {
  @override
  List<Dictionary> get dictionaries => const <Dictionary>[];
}

Widget _host(Widget layer) {
  return ProviderScope(
    overrides: <Override>[
      appProvider.overrideWith((ref) => _WarmSlotAppModel()),
    ],
    child: TranslationProvider(
      child: MaterialApp(
        builder: (context, child) => child ?? const SizedBox.shrink(),
        home: Scaffold(
          body: Center(child: SizedBox(width: 360, height: 360, child: layer)),
        ),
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

  final DictionarySearchResult realEmpty = DictionarySearchResult(
    searchTerm: '況に 一致しなくもないですね',
  );

  testWidgets('热槽 + 真实空结果：WebView 仍挂载，「未找到」盖板可见', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(_layer(keepWebViewWarm: true, result: realEmpty)),
    );
    await tester.pump();

    expect(
      find.byType(DictionaryPopupWebView),
      findsOneWidget,
      reason: '热槽 WebView 不得因空结果被 unmount（那会同步拆 WebView2）',
    );
    expect(
      find.byType(FushiPlaceholderMessage),
      findsOneWidget,
      reason: '空结果仍要告诉用户「未找到」，但以盖板而非拆树实现',
    );
  });

  testWidgets('热槽：有结果 → 空结果 → 有结果，同一把 GlobalKey 的 WebView 全程不换 element', (
    WidgetTester tester,
  ) async {
    final GlobalKey<DictionaryPopupWebViewState> key =
        GlobalKey<DictionaryPopupWebViewState>();
    DictionaryPopupLayer layer(DictionarySearchResult result) {
      return DictionaryPopupLayer(
        result: result,
        keepWebViewWarm: true,
        webViewKey: key,
        onDismiss: () {},
        onTextSelected: (String _, Rect __, List<Object?> ___, String ____) {},
        onLinkClick: (String _, Rect __) {},
        onMineEntry: (Map<String, String> _) async =>
            const MinePopupResult.told(),
        onDuplicateCheck: (String _, String __, _) async => false,
      );
    }

    await tester.pumpWidget(_host(layer(kPopupSearchingPlaceholderResult)));
    await tester.pump();
    final State<DictionaryPopupWebView>? seeded = key.currentState;
    expect(seeded, isNotNull);

    await tester.pumpWidget(_host(layer(realEmpty)));
    await tester.pump();
    expect(
      identical(key.currentState, seeded),
      isTrue,
      reason: '换到空结果时热槽 State 必须原样保留（不拆不建）',
    );

    await tester.pumpWidget(_host(layer(kPopupSearchingPlaceholderResult)));
    await tester.pump();
    expect(
      identical(key.currentState, seeded),
      isTrue,
      reason: '关栈回 seed 后仍是同一个 State（热槽全程存活）',
    );
  });

  testWidgets('非热槽 + 真实空结果：不挂 WebView，只渲染「未找到」占位（行为不变）', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(_layer(keepWebViewWarm: false, result: realEmpty)),
    );
    await tester.pump();

    expect(find.byType(DictionaryPopupWebView), findsNothing);
    expect(find.byType(FushiPlaceholderMessage), findsOneWidget);
  });

  // BUG-2784：点到 ♡ / ♪ / ～ 这类纯符号，查词前的清洗把查询词剥成空串，查询
  // 跑完、返回一个 searchTerm 为空的新结果。旧判据「searchTerm 非空才算查过」把它
  // 当成空闲占位，热槽上既没有词条也没有「未找到」盖板——一个空白框。
  testWidgets('BUG-2784 热槽 + 查询词被清洗成空串的真实结果：显示「未找到」盖板', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        _layer(
          keepWebViewWarm: true,
          result: DictionarySearchResult(searchTerm: ''),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(DictionaryPopupWebView), findsOneWidget);
    expect(
      find.byType(FushiPlaceholderMessage),
      findsOneWidget,
      reason: '查过了、没东西可查也是「未找到」，不能露出空 WebView',
    );
  });

  testWidgets('BUG-2784 热槽空闲占位单例：不出现「未找到」盖板', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        _layer(keepWebViewWarm: true, result: kPopupSearchingPlaceholderResult),
      ),
    );
    await tester.pump();

    expect(find.byType(DictionaryPopupWebView), findsOneWidget);
    expect(
      find.byType(FushiPlaceholderMessage),
      findsNothing,
      reason: '停驻的热槽还没查过任何词，盖「未找到」是误报',
    );
  });

  testWidgets('热槽 + 搜索中：仍是进度盖板，不出现「未找到」', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        _layer(
          keepWebViewWarm: true,
          result: kPopupSearchingPlaceholderResult,
          isSearching: true,
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(DictionaryPopupWebView), findsOneWidget);
    // 盖板立即铺底；加载指示器 150ms 后才露出（快查询不闪）。
    expect(find.byType(FushiDeferredLoading), findsOneWidget);
    expect(find.byType(FushiLoadingView), findsNothing);
    await tester.pump(kDeferredLoadingDelay);
    expect(find.byType(FushiLoadingView), findsOneWidget);
    expect(find.byType(FushiPlaceholderMessage), findsNothing);
  });
}
