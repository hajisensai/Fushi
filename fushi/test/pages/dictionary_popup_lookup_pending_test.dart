import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart'
    show DictionaryPopupShortcutRouting;
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/popup_settings_injection.dart';
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import 'package:fushi/src/lookup/popup_dictionary_entry.dart';
import '../helpers/source_guard.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/fixed_popup_dictionary_entry.dart';

/// 停驻的热槽页里加载动画无限循环（Windows WebView2 停驻仍 `IsVisible(true)`、文档仍
/// visible，空闲持续出帧）：宿主注入的 `window.lookupPending` 曾按「结果是搜索期占位
/// 单例」推 true，而热槽 seed / 复位 / 停驻 realm 挂的都是那个单例。现在由
/// `popupLookupPending`（层在屏上 && 查询进行中 && 还没有内容）唯一派生，
/// [DictionaryPopupLayer] 把它交给 [DictionaryPopupWebView.lookupPending]。
class _AppModel extends AppModel {
  _AppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _AppModelTheme();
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
        prefsRepo is _AppModelPrefs ? prefsRepo : _AppModelPrefs(prefsRepo),
      );

  @override
  late final DictionaryRepository dictRepo = _AppModelDict();
}

/// [_AppModel] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _AppModelPrefs extends PreferencesRepository {
  _AppModelPrefs(super.base) : super.sharing();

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

/// [_AppModel] 覆写的 [ThemeNotifier] 成员。
class _AppModelTheme extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

/// [_AppModel] 覆写的 [DictionaryRepository] 成员。
class _AppModelDict extends Fake implements DictionaryRepository {
  @override
  List<Dictionary> get dictionaries => const <Dictionary>[];
}

final GlobalKey<DictionaryPopupWebViewState> _webViewKey =
    GlobalKey<DictionaryPopupWebViewState>();

Widget _host({
  required bool visible,
  required bool isSearching,
  required DictionarySearchResult? result,
  DictionaryPopupShortcutRouting shortcutRouting =
      DictionaryPopupShortcutRouting.webView,
  GlobalKey<NavigatorState>? navigatorKey,
}) {
  const Size screen = Size(800, 600);
  return ProviderScope(
    overrides: <Override>[appProvider.overrideWith((ref) => _AppModel())],
    child: TranslationProvider(
      child: MaterialApp(
        navigatorKey: navigatorKey,
        home: Scaffold(
          body: Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              parkedPopupLayer(
                pos: const Rect.fromLTWH(10, 10, 360, 360),
                visible: visible,
                screen: screen,
                child: DictionaryPopupLayer(
                  shortcutRouting: shortcutRouting,
                  result: result,
                  isSearching: isSearching,
                  keepWebViewWarm: true,
                  webViewKey: _webViewKey,
                  onDismiss: () {},
                  onTextSelected:
                      (String _, Rect __, List<Object?> ___, String ____) {},
                  onLinkClick: (String _, Rect __) {},
                  onMineEntry: (Map<String, String> _) async =>
                      const MinePopupResult.told(),
                  onDuplicateCheck: (String _, String __, _) async => false,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

bool _injectedPending(WidgetTester tester) => tester
    .widget<DictionaryPopupWebView>(find.byType(DictionaryPopupWebView))
    .lookupPending;

void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
  });

  final DictionarySearchResult hit = DictionarySearchResult(
    searchTerm: 'あ',
    entries: <DictionaryEntry>[
      DictionaryEntry(word: '亜', reading: 'あ', meaning: 'sub'),
    ],
  );

  testWidgets('停驻 seed → 激活查词 → 结果到达 → 复位：pending false/true/false/false', (
    WidgetTester tester,
  ) async {
    // 停驻空闲（seed）：占位单例，层在屏外。
    await tester.pumpWidget(
      _host(
        visible: false,
        isSearching: false,
        result: kPopupSearchingPlaceholderResult,
      ),
    );
    expect(_injectedPending(tester), false);
    final State<DictionaryPopupWebView>? seeded = _webViewKey.currentState;

    // 复用热槽激活查词：结果对象仍是同一个占位单例，只有查询状态与可见性在变。
    await tester.pumpWidget(
      _host(
        visible: true,
        isSearching: true,
        result: kPopupSearchingPlaceholderResult,
      ),
    );
    expect(_injectedPending(tester), true);
    expect(
      identical(_webViewKey.currentState, seeded),
      true,
      reason: '同一个热槽 WebView，靠 lookupPending 独立比较触发重推',
    );

    await tester.pumpWidget(
      _host(visible: true, isSearching: false, result: hit),
    );
    expect(_injectedPending(tester), false, reason: '结果到达即 pending=false');

    await tester.pumpWidget(
      _host(
        visible: false,
        isSearching: false,
        result: kPopupSearchingPlaceholderResult,
      ),
    );
    expect(_injectedPending(tester), false, reason: '关栈复位回停驻空闲');
  });

  testWidgets('查询中但层被挪到屏外（对话框 / 就绪才显示）：pending=false', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        visible: false,
        isSearching: true,
        result: kPopupSearchingPlaceholderResult,
      ),
    );
    expect(_injectedPending(tester), false);
  });

  // BUG-5968 续：不经 controller 的弹窗层（默认 DictionaryPopupShortcutRouting.webView）
  // 自己登记为查词弹窗动作的执行体；「可见」= 层在屏上且没被别的整页路由盖住。
  group('弹窗层自己登记（DictionaryPopupGamepadRegistry）', () {
    tearDown(DictionaryPopupGamepadRegistry.debugClear);

    testWidgets('在屏上即可见；停驻屏外不算；卸载即出登记处', (WidgetTester tester) async {
      await tester.pumpWidget(
        _host(visible: false, isSearching: false, result: hit),
      );
      expect(DictionaryPopupGamepadRegistry.debugDepth, 1);
      expect(DictionaryPopupGamepadRegistry.visible.value, isFalse);

      await tester.pumpWidget(
        _host(visible: true, isSearching: false, result: hit),
      );
      expect(DictionaryPopupGamepadRegistry.visible.value, isTrue);
      expect(DictionaryPopupGamepadRegistry.current, isNotNull);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(DictionaryPopupGamepadRegistry.debugDepth, 0);
      expect(DictionaryPopupGamepadRegistry.visible.value, isFalse);
    });

    testWidgets('被别的整页路由盖住（TickerMode 关）不算可见，露出来恢复', (
      WidgetTester tester,
    ) async {
      final GlobalKey<NavigatorState> nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        _host(
          visible: true,
          isSearching: false,
          result: hit,
          navigatorKey: nav,
        ),
      );
      expect(DictionaryPopupGamepadRegistry.visible.value, isTrue);
      unawaited(
        nav.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold()),
        ),
      );
      await tester.pumpAndSettle();
      expect(DictionaryPopupGamepadRegistry.visible.value, isFalse);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      expect(DictionaryPopupGamepadRegistry.visible.value, isTrue);
    });

    testWidgets('controller 栈的层（stack）与不接动作的层（none）不自己登记', (
      WidgetTester tester,
    ) async {
      for (final DictionaryPopupShortcutRouting routing
          in <DictionaryPopupShortcutRouting>[
            DictionaryPopupShortcutRouting.stack,
            DictionaryPopupShortcutRouting.none,
          ]) {
        await tester.pumpWidget(
          _host(
            visible: true,
            isSearching: false,
            result: hit,
            shortcutRouting: routing,
          ),
        );
        expect(
          DictionaryPopupGamepadRegistry.debugDepth,
          0,
          reason: '$routing',
        );
      }
      // 同一个 WebView 换成自己登记：进登记处。
      await tester.pumpWidget(
        _host(visible: true, isSearching: false, result: hit),
      );
      expect(DictionaryPopupGamepadRegistry.debugDepth, 1);
    });
  });

  test('buildPopupEntriesJs 不再按占位单例身份推 pending', () {
    expect(
      buildPopupEntriesJs(
        kPopupSearchingPlaceholderResult,
        selection: _allVisible,
      ),
      contains('window.lookupPending = false;'),
      reason: '停驻 / seed / 复位的占位是空闲',
    );
    expect(
      buildPopupEntriesJs(
        kPopupSearchingPlaceholderResult,
        selection: _allVisible,
        pending: true,
      ),
      contains('window.lookupPending = true;'),
    );
    expect(
      buildPopupEntriesJs(hit, selection: _allVisible),
      contains('window.lookupPending = false;'),
    );
  });

  // BUG-3274：换词时隐藏的热槽层先收到搜索期占位（pending=false），popup.js 曾把它画成
  // 「未找到」留在 DOM 里，结果一慢、兜底强制翻可见就露出假空态。占位必须带 idle 标记，
  // 页面据此只画空占位盒。
  test('buildPopupEntriesJs 给空闲占位打 lookupIdle（BUG-3274）', () {
    expect(
      buildPopupEntriesJs(
        kPopupSearchingPlaceholderResult,
        selection: _allVisible,
        idle: true,
      ),
      contains('window.lookupIdle = true;'),
    );
    expect(
      buildPopupEntriesJs(hit, selection: _allVisible),
      contains('window.lookupIdle = false;'),
      reason: '真实结果（含查完为空）不是空闲占位',
    );
    // 掩注释 + 折叠空白：只钉语义，不钉 `dart format` 的换行与尾逗号。
    final String webView = compactCode(
      File(
        'lib/src/pages/implementations/dictionary_popup_webview.dart',
      ).readAsStringSync(),
    );
    expect(
      webView,
      matches(
        RegExp(
          r'identical\(widget\.result,kPopupSearchingPlaceholderResult,?\);',
        ),
      ),
      reason: 'in-app 推送必须按占位单例身份下发 lookupIdle',
    );
    // P1-B：字面量与拦截取回两条投递路径都必须带上同一个 idle（缺一条就会在大结果
    // 时退回 BUG-3274 的假空态）。
    expect(
      RegExp(r'idle:idle[,)]').allMatches(webView).length,
      greaterThanOrEqualTo(2),
      reason:
          '字面量（buildPopupEntriesJs）与取回（buildPopupFetchedEntriesJs）'
          '两条路径都要下发 lookupIdle',
    );
  });
}

/// 不关任何词典的选择。
const DictionarySelection _allVisible = DictionarySelection(
  hiddenDictionaryNames: <String>{},
  termDictionaryOrder: <String>[],
);
