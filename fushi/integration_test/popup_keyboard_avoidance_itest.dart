import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart'
    show DictionaryPopupLayer;
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart'
    show HomePage, HomeTab;
import 'package:fushi_dictionary/fushi_dictionary.dart' show Dictionary;
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

import 'helpers/library_fixture.dart' show readyAppModel;
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// 真机复测：查词浮卡的软键盘避让（PR #5330 跟进）。
///
/// 首页查词 tab → 生产 `_pushNestedPopup` 把「足」的浮卡开在屏幕上部（卡片向下铺，
/// 下半截落在键盘区）→ 打开卡内「内容内搜索」并聚焦输入框 → 软键盘弹起 → 断言整张卡
/// 在键盘上沿之上 → 收起键盘 → 断言卡片回到原位原尺寸。
///
/// 截图由宿主侧 `adb exec-out screencap -p` 按 logcat 里的 `[kbd-shot] <name>` 标记抓取
/// （本测试在每个标记后停 5s 给宿主留出截图时间）。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('查词浮卡随软键盘上移并收矮，键盘收起回原位', (WidgetTester tester) async {
    await launchFushiTestApp();
    expect(await waitForHome(tester), isTrue, reason: '主页应在 90s 内出现');
    await tester.pump(const Duration(seconds: 2));

    final AppModel appModel = await readyAppModel(tester);
    expect(await _seedDictionary(tester, appModel), isTrue);

    HomePage.debugSelectTab!(HomeTab.dictionaries);
    await tester.pump(const Duration(seconds: 2));
    final HomeDictionarySearchDebug page =
        tester.state(find.byType(HomeDictionaryPage))
            as HomeDictionarySearchDebug;

    final double dpr = tester.view.devicePixelRatio;
    final Size screen = tester.view.physicalSize / dpr;
    debugPrint('[kbd-probe] screen=$screen dpr=$dpr');

    // 浮卡只能从结果区点出：根 Overlay 浮层由结果区 build 的帧后回调
    // _syncPopupOverlay 插入。先查一次把结果区挂上（BUG-6228）。
    await page.debugSearch('足');
    for (int i = 0; i < 20 && page.debugIsSearching; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    await tester.pump(const Duration(milliseconds: 500));

    final int matches = await page.debugOpenPopup(
      '足',
      selectionRect: Rect.fromLTWH(
        screen.width * 0.3,
        screen.height * 0.18,
        24,
        24,
      ),
    );
    expect(matches, greaterThan(0));
    expect(await _waitForExpression(tester, page, '足'), isTrue);
    await _settle(tester, 2);

    final Rect before = _cardRect(tester, screen);
    debugPrint('[kbd-probe] before card=$before inset=${_inset(tester)}');
    await _shot(tester, 'before');

    // 走快捷键 popupOpenFind 的同一入口：Flutter 持焦时打开卡内搜索，再把键盘焦点交进
    // WebView（BUG-6225 Android：原生 requestFocus + showSoftInput；引擎随之发 viewFocused，
    // Flutter 焦点与输入法 client 交给平台视图，BUG-6227）。软键盘必须由网页输入框拉起，
    // 不再拿 Flutter 文本框兜底。
    expect(await page.debugOpenFindInTopPopup(), isTrue);
    expect(
      await _waitInset(tester, (double v) => v > 0, seconds: 8),
      isTrue,
      reason: '打开卡内搜索后软键盘应由网页输入框弹起',
    );
    final dynamic active = await page.debugEvaluateTopPopup(
      "(function(){ const a = document.activeElement; "
      "return !!(a && a.classList.contains('fushi-find-input')) && document.hasFocus(); })()",
    );
    expect(active, isTrue, reason: '网页焦点应在搜索框上，且文档持有系统焦点');
    final String primary =
        FocusManager.instance.primaryFocus?.debugLabel ?? '<none>';
    expect(
      primary,
      contains('PlatformView'),
      reason: 'Flutter 焦点应交给浮卡平台视图（输入法 client 才归 WebView）',
    );
    const String keyboardSource = 'webview-find-input';
    await _settle(tester, 2);
    final double inset = _inset(tester);
    final Rect up = _cardRect(tester, screen);
    debugPrint(
      '[kbd-probe] keyboard source=$keyboardSource inset=$inset card=$up '
      'keyboardTop=${screen.height - inset}',
    );
    await _shot(tester, 'keyboard');
    expect(
      up.bottom,
      lessThanOrEqualTo(screen.height - inset + 0.5),
      reason: '键盘弹起时整张卡必须在键盘上沿之上',
    );
    if (before.bottom > screen.height - inset) {
      expect(up.bottom, lessThan(before.bottom), reason: '原本被盖住的卡必须上移');
    }

    // 收起键盘。
    await page.debugEvaluateTopPopup(
      "(function(){ const a = document.activeElement; if (a && a.blur) a.blur(); "
      "return true; })()",
    );
    FocusManager.instance.primaryFocus?.unfocus();
    await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    expect(
      await _waitInset(tester, (double v) => v == 0, seconds: 8),
      isTrue,
      reason: '软键盘应收起',
    );
    await _settle(tester, 2);
    final Rect after = _cardRect(tester, screen);
    debugPrint('[kbd-probe] after card=$after inset=${_inset(tester)}');
    await _shot(tester, 'after');
    expect(after, before, reason: '键盘收起后卡片回到原位原尺寸');

    page.debugClosePopup();
    await tester.pump(const Duration(seconds: 1));
  });
}

double _inset(WidgetTester tester) =>
    tester.view.viewInsets.bottom / tester.view.devicePixelRatio;

/// 屏上那张查词卡（停在屏外的热槽 / 停驻层除外）。
Rect _cardRect(WidgetTester tester, Size screen) {
  for (final Element e in find.byType(DictionaryPopupLayer).evaluate()) {
    final RenderBox? box = e.renderObject as RenderBox?;
    if (box == null || !box.hasSize) continue;
    final Rect r = box.localToGlobal(Offset.zero) & box.size;
    if (r.left < screen.width && r.height > 0) return r;
  }
  fail('屏上没有查词卡');
}

Future<void> _settle(WidgetTester tester, int seconds) async {
  for (int i = 0; i < seconds * 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _shot(WidgetTester tester, String name) async {
  debugPrint('[kbd-shot] $name');
  await _settle(tester, 5);
}

Future<bool> _waitInset(
  WidgetTester tester,
  bool Function(double) ok, {
  required int seconds,
}) async {
  for (int i = 0; i < seconds * 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (ok(_inset(tester))) return true;
  }
  return false;
}

Future<bool> _waitForExpression(
  WidgetTester tester,
  HomeDictionarySearchDebug page,
  String expression,
) async {
  // 词头带读音时渲染成 ruby（<rt> 里是振假名），textContent 会是「足あし」：
  // 去掉 rt / rp 只比词头本身。
  dynamic raw;
  for (int i = 0; i < 80; i++) {
    await tester.pump(const Duration(milliseconds: 250));
    raw = await page.debugEvaluateTopPopup(
      "(function(){ const e = document.querySelector('.entry .expression'); "
      "if (!e) return ''; const c = e.cloneNode(true); "
      "c.querySelectorAll('rt, rp').forEach(function(n){ n.remove(); }); "
      "return c.textContent || ''; })()",
    );
    if (raw is String && raw.trim() == expression) return true;
  }
  debugPrint('[kbd-probe] expression never matched, last=$raw');
  return false;
}

/// 一本只为本用例服务的词典：「足」的释义铺 60 行，让浮卡撑到最大高度。
Future<bool> _seedDictionary(WidgetTester tester, AppModel appModel) async {
  const String title = 'FushiKeyboardAvoidProbeDict';
  if (appModel.dictRepo.dictionaries.any((Dictionary d) => d.name == title)) {
    return true;
  }
  final Directory cacheDir = await getTemporaryDirectory();
  final File dictFile = File('${cacheDir.path}/kbd_avoid_dict.zip');
  final Map<String, dynamic> index = <String, dynamic>{
    'title': title,
    'format': 3,
    'revision': 'kbd-avoid-probe-1',
    'sequenced': false,
  };
  final List<List<dynamic>> termBank = <List<dynamic>>[
    <dynamic>[
      '足',
      'あし',
      '',
      '',
      0,
      <dynamic>[for (int i = 0; i < 60; i++) 'keyboard probe line $i 足'],
      0,
      '',
    ],
  ];
  List<int> bytes(Object json) => utf8.encode(jsonEncode(json));
  final List<int> indexBytes = bytes(index);
  final List<int> termBytes = bytes(termBank);
  final Archive archive = Archive()
    ..addFile(ArchiveFile('index.json', indexBytes.length, indexBytes))
    ..addFile(ArchiveFile('term_bank_1.json', termBytes.length, termBytes));
  dictFile.parent.createSync(recursive: true);
  await dictFile.writeAsBytes(ZipEncoder().encode(archive)!, flush: true);

  final ValueNotifier<String> progress = ValueNotifier<String>('');
  bool ok = false;
  try {
    await appModel.dictionaryMaintenance.importDictionary(
      file: dictFile,
      progressNotifier: progress,
      onImportSuccess: () => ok = true,
    );
  } finally {
    progress.dispose();
  }
  await tester.pump(const Duration(seconds: 1));
  return ok ||
      appModel.dictRepo.dictionaries.any((Dictionary d) => d.name == title);
}
