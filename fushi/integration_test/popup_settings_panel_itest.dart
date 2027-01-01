import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/lookup/lookup_popup_panel_spec.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/lookup/popup_nav_options.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart'
    show DictionaryPopupWebView, DictionaryPopupWebViewState;
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart'
    show HomePage, HomeTab;
import 'package:fushi/src/utils/components/settings_shared.dart'
    show AdaptiveSettingsRow;
import 'package:fushi_dictionary/fushi_dictionary.dart' show Dictionary;
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

import 'helpers/focus_driver.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// 真 app 复测：查词弹窗里的「弹窗设置」面板——开着面板改，弹窗当场跟着变。
///
/// 路径：首页查词 tab → 生产 `_pushNestedPopup` 开「足」的弹窗（真 WebView）→ 滚到 200px →
/// 「⋯」→「弹窗设置」（走 popup.js onclick → `onOpenSettings` 桥 → Flutter 面板）→ 焦点驱动切到
/// 「跳转」把跳转条挪到另一边 → 切到「排版」改列数 → 每改一次断言：弹窗旁的跳转条 / 弹窗里的列数变了、
/// 偏好写进去了、还是同一个 WebView、同一个词、同一个滚动位置 → 关面板，弹窗还在。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('弹窗设置面板：改跳转条位置与列数，弹窗当场跟着变', (WidgetTester tester) async {
    await launchFushiTestApp();
    expect(await waitForHome(tester), isTrue, reason: '主页应在 90s 内出现');
    await tester.pump(const Duration(seconds: 2));

    // 真 App 的隔离配置默认拦截 Tab，先启用键盘焦点导航再走面板。
    final AppModel appModel = await enableFocusNavigation(tester);
    expect(await _seedDictionary(tester, appModel), isTrue);
    final PreferencesRepository prefs = appModel.prefsRepo;
    final PopupNavDisplay oldDisplay = prefs.popupNavDisplay;
    final bool oldLeft = prefs.popupNavLeft;
    final int oldColumns = prefs.popupDictionaryColumns;
    addTearDown(() async {
      await prefs.setPopupNavDisplay(oldDisplay);
      await prefs.setPopupNavLeft(oldLeft);
      prefs.setPopupDictionaryColumns(oldColumns);
    });
    await prefs.setPopupNavDisplay(PopupNavDisplay.bar);
    await prefs.setPopupNavLeft(false);
    prefs.setPopupDictionaryColumns(2);

    expect(HomePage.debugSelectTab, isNotNull);
    HomePage.debugSelectTab!(HomeTab.dictionaries);
    await tester.pump(const Duration(seconds: 2));
    final HomeDictionarySearchDebug page =
        tester.state(find.byType(HomeDictionaryPage))
            as HomeDictionarySearchDebug;
    await page.debugSearch('足');
    for (int i = 0; i < 20 && page.debugIsSearching; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    await tester.pump(const Duration(milliseconds: 500));
    expect(await page.debugOpenPopup('足'), greaterThan(0));
    expect(await _waitForExpression(tester, page, '足'), isTrue);
    final Object? webView = page.debugTopPopupWebViewState;

    await page.debugEvaluateTopPopup(
      'document.scrollingElement.scrollTop = 200; true',
    );
    await tester.pump(const Duration(milliseconds: 300));
    final int scroll = await _evalInt(
      page,
      'document.scrollingElement.scrollTop',
    );
    expect(scroll, greaterThan(150));
    await _shotPopup(page, 'panel-01-before');

    // ① 「⋯」→「弹窗设置」。
    await page.debugEvaluateTopPopup(
      "document.querySelector('.entry-header.is-active .head-more').click(); true",
    );
    await tester.pump(const Duration(milliseconds: 600));
    await _shotPopup(page, 'panel-02-more');
    expect(
      await _evalInt(
        page,
        "(function(){var row=document.querySelector('.fushi-more-menu .fushi-more-settings');"
        ' row.click(); return 1;})()',
      ),
      1,
    );
    final Finder panel = find.byKey(
      const ValueKey<String>('lookup_popup_settings_panel'),
    );
    expect(await _waitFor(tester, () => panel.evaluate().isNotEmpty), isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect((await captureFlutterFrame(tester, 'panel-03-open')).saved, isTrue);

    final FocusDriver driver = FocusDriver(tester);
    // 分段与滑杆各是一个焦点停靠点，左右方向键调它；停靠点包在控件外面一层。
    Future<void> step(Finder control, int steps) async {
      final Finder stop = find.ancestor(
        of: control,
        matching: find.byType(FushiFocusTarget),
      );
      expect(await driver.requestFocusInside(stop.first), isTrue);
      await driver.adjust(steps: steps);
      await tester.pump(const Duration(milliseconds: 600));
    }

    Finder label(String text) =>
        find.descendant(of: panel, matching: find.text(text)).first;

    // ② 「跳转」：放到左边。
    await step(label(LookupPopupPanelPage.buttons.label), 1);
    await step(label(t.popup_nav_side_right), -1);
    expect(prefs.popupNavLeft, isTrue);
    expect(
      await _waitForEval(
        tester,
        page,
        'window.popupNavLeft === true ? 1 : 0',
        1,
      ),
      isTrue,
      reason: '弹窗要当场收到换边',
    );
    // 跳转条画在弹窗外侧（放得下的时候）：换到弹窗左边。
    final Finder bar = find.byKey(const ValueKey<String>('popup-jump-bar'));
    if (bar.evaluate().isNotEmpty) {
      final Rect placed = tester.getRect(bar);
      final Rect popup = tester.getRect(
        find.byType(DictionaryPopupWebView).last,
      );
      if (placed.height > placed.width) {
        expect(placed.center.dx, lessThan(popup.center.dx));
      }
    }
    await _shotPopup(page, 'panel-04-nav-left');
    expect(
      (await captureFlutterFrame(tester, 'panel-04-nav-left')).saved,
      isTrue,
    );

    // ③ 「排版」：列数滑杆右移一格。
    await step(label(LookupPopupPanelPage.jump.label), 1);
    await step(
      find
          .descendant(
            of: find.byWidgetPredicate(
              (Widget w) =>
                  w is AdaptiveSettingsRow &&
                  w.title == t.popup_dictionary_max_columns,
            ),
            matching: find.byType(GestureDetector),
          )
          .first,
      1,
    );
    final int columns = prefs.popupDictionaryColumns;
    expect(columns, isNot(2));
    expect(
      await _waitForEval(
        tester,
        page,
        "parseInt(getComputedStyle(document.documentElement).getPropertyValue('--dict-columns'),10)",
        columns,
      ),
      isTrue,
      reason: '弹窗里的列数上限要当场跟着变',
    );
    await _shotPopup(page, 'panel-05-columns');
    expect(
      (await captureFlutterFrame(tester, 'panel-05-columns')).saved,
      isTrue,
    );

    // ④ 关面板：弹窗、当前查词、滚动位置都在。
    // 关闭按钮自己的焦点节点不外露，Tab 走过去（requestFocusInside 找不到节点会退到祖先上）。
    expect(
      await driver.focusWidget(
        find.byKey(const ValueKey<String>('lookup_popup_settings_close')),
      ),
      isTrue,
    );
    await driver.activate();
    expect(await _waitFor(tester, () => panel.evaluate().isEmpty), isTrue);
    expect(page.debugPopupStackShape.depth, 1);
    expect(identical(page.debugTopPopupWebViewState, webView), isTrue);
    expect(await _waitForExpression(tester, page, '足'), isTrue);
    expect(
      await _evalInt(page, 'document.scrollingElement.scrollTop'),
      closeTo(scroll, 60),
      reason: '改设置只重排，不重新渲染，也不回到顶部',
    );
    await _shotPopup(page, 'panel-06-closed');

    // ⑤ 再打开，焦点在弹窗里按 Esc：只关面板，弹窗还在。弹窗的按键桥只认真键（isTrusted），这里从
    // 它回传给 app 的那一步开始走。
    await page.debugEvaluateTopPopup(
      "document.querySelector('.entry-header.is-active .head-more').click(); true",
    );
    await tester.pump(const Duration(milliseconds: 600));
    await page.debugEvaluateTopPopup(
      "document.querySelector('.fushi-more-menu .fushi-more-settings').click(); true",
    );
    expect(await _waitFor(tester, () => panel.evaluate().isNotEmpty), isTrue);
    await tester.pump(const Duration(seconds: 1));
    await page.debugEvaluateTopPopup(
      "window.flutter_inappwebview.callHandler('${PopupBridge.hostInputToken.wireName}', 'Escape'); true",
    );
    expect(await _waitFor(tester, () => panel.evaluate().isEmpty), isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(page.debugPopupStackShape.depth, 1, reason: 'Esc 先关面板，不连弹窗一起关');
    expect(identical(page.debugTopPopupWebViewState, webView), isTrue);
    await _shotPopup(page, 'panel-07-escape');

    page.debugClosePopup();
    await tester.pump(const Duration(seconds: 1));
  });
}

Future<bool> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (int i = 0; i < 40; i++) {
    if (ready()) return true;
    await tester.pump(const Duration(milliseconds: 250));
  }
  return ready();
}

Future<bool> _waitForEval(
  WidgetTester tester,
  HomeDictionarySearchDebug page,
  String source,
  int expected,
) async {
  for (int i = 0; i < 40; i++) {
    if (await _evalInt(page, source) == expected) return true;
    await tester.pump(const Duration(milliseconds: 250));
  }
  return false;
}

/// 弹窗是原生 WebView，根 RenderView 的抓帧里没有它的像素，单独抓。
Future<void> _shotPopup(HomeDictionarySearchDebug page, String name) async {
  final Object? state = page.debugTopPopupWebViewState;
  final ObserveShot shot = await captureWebViewWith(name, () async {
    if (state is! DictionaryPopupWebViewState) return null;
    final List<int>? png = await state.debugCaptureWebView();
    return png == null ? null : Uint8List.fromList(png);
  });
  expect(shot.saved && shot.nonBlank, isTrue, reason: '弹窗截图 $name 为空');
}

/// 轮询顶层弹窗 WebView 的首个词头文本，直到等于 [expression]。
Future<bool> _waitForExpression(
  WidgetTester tester,
  HomeDictionarySearchDebug page,
  String expression,
) async {
  for (int i = 0; i < 80; i++) {
    await tester.pump(const Duration(milliseconds: 250));
    final dynamic raw = await page.debugEvaluateTopPopup(
      "(document.querySelector('.entry .expression') || {}).textContent || ''",
    );
    if (raw is String && raw.trim() == expression) return true;
  }
  return false;
}

Future<int> _evalInt(HomeDictionarySearchDebug page, String source) async {
  final dynamic raw = await page.debugEvaluateTopPopup(source);
  if (raw is num) return raw.round();
  if (raw is String) return int.tryParse(raw) ?? -1;
  return -1;
}

/// 造一本只为本用例服务的 yomitan 词典：「足」的释义铺 160 段占位，让弹窗滚得动。
Future<bool> _seedDictionary(WidgetTester tester, AppModel appModel) async {
  final Directory cacheDir = await getTemporaryDirectory();
  final File dictFile = File('${cacheDir.path}/popup_panel_dict.zip');
  final Map<String, dynamic> index = <String, dynamic>{
    'title': 'FushiPopupPanelProbeDict',
    'format': 3,
    'revision': 'popup-panel-probe-1',
    'sequenced': false,
  };
  final List<dynamic> ashiGloss = <dynamic>[
    for (int i = 0; i < 160; i++) 'popup panel filler line $i',
  ];
  List<dynamic> term(String word, String reading, List<dynamic> gloss) =>
      <dynamic>[word, reading, '', '', 0, gloss, 0, ''];
  final List<List<dynamic>> termBank = <List<dynamic>>[
    term('足', 'あし', ashiGloss),
  ];

  final Archive archive = Archive()
    ..addFile(_jsonFile('index.json', index))
    ..addFile(_jsonFile('term_bank_1.json', termBank));
  final List<int> zipBytes = ZipEncoder().encode(archive)!;
  dictFile.parent.createSync(recursive: true);
  await dictFile.writeAsBytes(zipBytes, flush: true);

  final ValueNotifier<String> progress = ValueNotifier<String>('');
  bool ok = false;
  try {
    await appModel.dictionaryMaintenance.importDictionary(
      file: dictFile,
      progressNotifier: progress,
      onImportSuccess: () => ok = true,
    );
  } catch (e, stack) {
    debugPrint('[popup-panel] dictionary import failed: $e\n$stack');
  } finally {
    progress.dispose();
  }
  await tester.pump(const Duration(seconds: 1));
  final bool installed =
      ok ||
      appModel.dictRepo.dictionaries.any(
        (Dictionary d) => d.name == 'FushiPopupPanelProbeDict',
      );
  debugPrint('[popup-panel] dictionary seed success=$installed');
  return installed;
}

ArchiveFile _jsonFile(String name, Object json) {
  final List<int> bytes = utf8.encode(jsonEncode(json));
  return ArchiveFile(name, bytes.length, bytes);
}
