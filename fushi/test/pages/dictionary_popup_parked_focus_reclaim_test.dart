import 'dart:ui' show FlutterView;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/native_surface_focus_arbiter.dart';
import 'package:fushi/src/lookup/popup_dictionary_entry.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/dictionary_repository.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_controller.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/sync/desktop_foreground_guard.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fixed_popup_dictionary_entry.dart';
import '../helpers/memory_prefs.dart';
import '../helpers/test_platform_services.dart';

class _TestAppModel extends AppModel {
  _TestAppModel() : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
    themeNotifier = _TestThemeNotifier();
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
        prefsRepo is _TestPrefs ? prefsRepo : _TestPrefs(prefsRepo),
      );

  @override
  late final DictionaryRepository dictRepo = _TestDictRepo();
}

class _TestPrefs extends PreferencesRepository {
  _TestPrefs(super.base) : super.sharing();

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

class _TestThemeNotifier extends Fake implements ThemeNotifier {
  @override
  double get appUiScale => 1.0;
}

class _TestDictRepo extends Fake implements DictionaryRepository {
  @override
  List<Dictionary> get dictionaries => const <Dictionary>[];
}

DictionarySearchResult _resultFor(String term) => DictionarySearchResult(
  searchTerm: term,
  entries: <DictionaryEntry>[
    DictionaryEntry(word: term, reading: term, meaning: 'meaning of $term'),
  ],
);

Widget _buildPopupStackHost(DictionaryPopupController controller) {
  const Size screen = Size(1000, 700);
  return ProviderScope(
    overrides: <Override>[appProvider.overrideWith((Ref _) => _TestAppModel())],
    child: TranslationProvider(
      child: MaterialApp(
        home: Scaffold(
          body: ListenableBuilder(
            listenable: controller,
            builder: (BuildContext context, Widget? _) => Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                for (final DictionaryPopupEntry entry in controller.entries)
                  parkedPopupLayer(
                    key: ObjectKey(entry),
                    pos: const Rect.fromLTWH(20, 20, 360, 360),
                    visible: entry.visible,
                    screen: screen,
                    child: DictionaryPopupLayer(
                      result: entry.result,
                      keepWebViewWarm: entry.isWarmSlot,
                      webViewKey: entry.webViewKey,
                      onDismiss: () {},
                      onTextSelected:
                          (
                            String _,
                            Rect __,
                            List<Object?> ___,
                            String ____,
                          ) {},
                      onLinkClick: (String _, Rect __) {},
                      onMineEntry: (Map<String, String> _) async =>
                          const MinePopupResult.told(),
                      onDuplicateCheck: (String _, String __, _) async => false,
                    ),
                  ),
                ...parkedRealmPopupLayers(
                  parkedRealms: controller.parkedRealms,
                  screen: screen,
                  isDark: false,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  declareMemoryMediaSourceDb();

  late List<int> viewFocusRequests;

  setUp(() {
    viewFocusRequests = <int>[];
    final void Function(FlutterView) original =
        NativeSurfaceFocusArbiter.requestViewFocus;
    NativeSurfaceFocusArbiter.requestViewFocus = (FlutterView view) =>
        viewFocusRequests.add(view.viewId);
    DesktopForegroundGuard.debugMainWindowForeground = true;
    addTearDown(() {
      NativeSurfaceFocusArbiter.requestViewFocus = original;
      DesktopForegroundGuard.debugMainWindowForeground = null;
    });
  });

  testWidgets('三层嵌套弹窗逐层出栈转入 parkedRealms 时，每次离屏都把 OS 视图焦点交回 FlutterView', (
    WidgetTester tester,
  ) async {
    final DictionaryPopupController controller = DictionaryPopupController(
      lowMemory: false,
    );
    addTearDown(controller.dispose);

    // 预热隐藏热槽不应触发 OS 焦点回收。
    controller.seedWarmSlot();
    await tester.pumpWidget(_buildPopupStackHost(controller));
    await tester.pump();
    expect(viewFocusRequests, isEmpty, reason: '初始停驻的隐藏热槽本就不在屏上');

    // L0（热槽）→ L1 → L2 三层嵌套。
    final DictionaryPopupEntry l0 = controller.beginTop(
      term: 'とりあえず',
      rect: const Rect.fromLTWH(10, 10, 40, 20),
      reuseWarmSlot: true,
      replaceStack: false,
      visible: true,
      initialResult: _resultFor('とりあえず'),
    );
    controller.fillResult(l0, result: _resultFor('とりあえず'), allLoaded: true);
    final DictionaryPopupEntry l1 = controller.pushChild(
      term: 'さしあたって',
      rect: const Rect.fromLTWH(30, 30, 40, 20),
      parentIndex: 0,
      visible: true,
    );
    controller.fillResult(l1, result: _resultFor('さしあたって'), allLoaded: true);
    final DictionaryPopupEntry l2 = controller.pushChild(
      term: '暮らし',
      rect: const Rect.fromLTWH(50, 50, 40, 20),
      parentIndex: 1,
      visible: true,
    );
    controller.fillResult(l2, result: _resultFor('暮らし'), allLoaded: true);
    await tester.pump();

    final DictionaryPopupWebViewState? l1StateBeforePark =
        l1.webViewKey.webViewState;
    expect(l1StateBeforePark, isNotNull);
    expect(viewFocusRequests, isEmpty);

    // Esc #1：关 L2 → L2 转入 parkedRealms（layerOnScreen: true → false）。
    controller.dismissAt(2);
    await tester.pump();
    expect(controller.parkedRealms, contains(l2.webViewKey));
    expect(viewFocusRequests, hasLength(1), reason: 'L2 转入停驻区必须交回 OS 视图焦点');

    // Esc #2：关 L1 → L1 通过 GlobalKey 搬入 parkedRealmPopupLayer（State 存活但离屏）。
    controller.dismissAt(1);
    await tester.pump();
    expect(controller.parkedRealms, contains(l1.webViewKey));
    expect(
      l1.webViewKey.webViewState,
      same(l1StateBeforePark),
      reason: '停驻复用依赖 GlobalKey 保住同一 State，焦点回收必须走 didUpdateWidget',
    );
    expect(
      viewFocusRequests,
      hasLength(2),
      reason: 'L1 搬进停驻区必须交回 OS 视图焦点，否则 L0 永远收不到第三次 Esc',
    );

    // Esc #3：关 L0（热槽隐藏，layerOnScreen: true → false）。
    controller.dismissAt(0);
    await tester.pump();
    expect(controller.hasVisiblePopup, isFalse);
    expect(viewFocusRequests, hasLength(3), reason: '热槽隐藏同样离开屏幕，应交回 OS 视图焦点');

    // 热槽已隐藏，卸载整棵树时不重复触发。
    viewFocusRequests.clear();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(viewFocusRequests, isEmpty);
  });

  testWidgets('低内存模式不停驻（直接卸载）时，在屏弹窗 dispose 同样交回 OS 视图焦点', (
    WidgetTester tester,
  ) async {
    final DictionaryPopupController controller = DictionaryPopupController(
      lowMemory: true,
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_buildPopupStackHost(controller));
    final DictionaryPopupEntry l0 = controller.beginTop(
      term: 'とりあえず',
      rect: const Rect.fromLTWH(10, 10, 40, 20),
      reuseWarmSlot: false,
      replaceStack: true,
      visible: true,
      initialResult: _resultFor('とりあえず'),
    );
    controller.fillResult(l0, result: _resultFor('とりあえず'), allLoaded: true);
    final DictionaryPopupEntry l1 = controller.pushChild(
      term: 'さしあたって',
      rect: const Rect.fromLTWH(30, 30, 40, 20),
      parentIndex: 0,
      visible: true,
    );
    controller.fillResult(l1, result: _resultFor('さしあたって'), allLoaded: true);
    await tester.pump();
    expect(viewFocusRequests, isEmpty);

    controller.dismissAt(1);
    await tester.pump();
    expect(controller.parkedRealms, isEmpty);
    expect(
      viewFocusRequests,
      hasLength(1),
      reason: '低内存模式不经 parkedRealms，dispose 退场路径也必须交回 OS 视图焦点',
    );

    controller.dismissAt(0);
    await tester.pump();
    expect(viewFocusRequests, hasLength(2));
  });

  testWidgets('主窗不在前台时，弹窗离屏与卸载都不请求 OS 视图焦点（BUG-1619）', (
    WidgetTester tester,
  ) async {
    final DictionaryPopupController controller = DictionaryPopupController(
      lowMemory: false,
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_buildPopupStackHost(controller));
    final DictionaryPopupEntry l0 = controller.beginTop(
      term: 'とりあえず',
      rect: const Rect.fromLTWH(10, 10, 40, 20),
      reuseWarmSlot: false,
      replaceStack: true,
      visible: true,
      initialResult: _resultFor('とりあえず'),
    );
    controller.fillResult(l0, result: _resultFor('とりあえず'), allLoaded: true);
    final DictionaryPopupEntry l1 = controller.pushChild(
      term: 'さしあたって',
      rect: const Rect.fromLTWH(30, 30, 40, 20),
      parentIndex: 0,
      visible: true,
    );
    controller.fillResult(l1, result: _resultFor('さしあたって'), allLoaded: true);
    await tester.pump();

    DesktopForegroundGuard.debugMainWindowForeground = false;
    controller.dismissAt(1);
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(
      viewFocusRequests,
      isEmpty,
      reason: '主窗不在前台时请求 OS 焦点会触发 Win32 SetFocus 抢前台',
    );
  });
}
