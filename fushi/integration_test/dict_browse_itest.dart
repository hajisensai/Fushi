import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show DiagnosticsNode, FlutterExceptionHandler;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_engine.dart';
import 'package:fushi/src/models/dictionary_page_mode.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_view.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/focus_driver.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// 词典翻阅（spec docs/specs/2026-12-10-mdx-browse-mode.md 第 4 批验收）全路径录制：
/// 隔离根里导入一本 MDX（大辞林）→ 查词结果卡头「在大辞林中翻阅」→ 翻阅三栏（候选 +
/// 整条阅读）→ 下一条 / 上一条 → 正文 `entry://` 跳转 → 划词弹现有查词弹窗 → 索引的
/// 付録页 → 竖排。每一步抓 Flutter 图层（工具栏 / 候选 / 邻条）与阅读区 WebView 两张，
/// 关键状态写进 `browse.jsonl`。
///
/// 跑法（fushi/ 下，离屏、隔离数据根 / WebView2 profile）：
///   dart tool/heavy.dart -- powershell -ExecutionPolicy Bypass -File \
///     tool/run_windows_itest.ps1 -RunId dict-browse \
///     -DartDefine FUSHI_DICT_BROWSE_DIR=D:/dicts/DAIJIRIN2.J \
///     integration_test/dict_browse_itest.dart
const String _dictDir = String.fromEnvironment('FUSHI_DICT_BROWSE_DIR');
const String _word = String.fromEnvironment(
  'FUSHI_DICT_BROWSE_WORD',
  defaultValue: 'きく',
);

/// `debugCaptureWebView` 回 `List<int>?`，抓图助手要 `Uint8List?`。
Future<Uint8List?> Function() _png(Future<List<int>?> Function() capture) =>
    () async {
      final List<int>? bytes = await capture();
      return bytes == null ? null : Uint8List.fromList(bytes);
    };

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'dictionary browse full path',
    skip: _dictDir.isEmpty,
    timeout: const Timeout(Duration(minutes: 40)),
    (WidgetTester tester) async {
      final FlutterExceptionHandler? testErrorHandler = FlutterError.onError;
      addTearDown(() => FlutterError.onError = testErrorHandler);
      await launchFushiTestApp();
      expect(await waitForHome(tester), isTrue);
      final List<String> flutterErrors = <String>[];
      FlutterError.onError = (FlutterErrorDetails details) {
        final String head = details.exceptionAsString().split('\n').first;
        flutterErrors.add(head);
        debugPrint('[dict-browse][flutter-error] $head');
        // 前几条带上栈与上下文：真机里的框架断言多半在单测里复现不出来，要靠这里定位。
        if (head.contains('ScrollController is attached to more than one') &&
            flutterErrors
                    .where((String e) => e.contains('ScrollController'))
                    .length <=
                2) {
          // 出错这一刻哪条滚动条的控制器挂了多个位置、它在哪棵子树里。
          for (final Element e
              in find
                  .byWidgetPredicate((Widget w) => w is RawScrollbar)
                  .evaluate()) {
            final ScrollController? c =
                (e.widget as RawScrollbar).controller ??
                PrimaryScrollController.maybeOf(e);
            if ((c?.positions.length ?? 0) <= 1) continue;
            final List<String> chain = <String>[];
            e.visitAncestorElements((Element a) {
              final String name = a.widget.runtimeType.toString();
              if (!name.startsWith('_') && chain.length < 60) chain.add(name);
              return true;
            });
            debugPrint(
              '[dict-browse][scroll-diag] positions=${c!.positions.length} '
              'chain=${chain.join(' < ')}',
            );
          }
        }
        if (flutterErrors.length <= 3) {
          debugPrint('[dict-browse][flutter-error-detail] ${details.context}');
          for (final DiagnosticsNode n
              in details.informationCollector?.call() ??
                  const <DiagnosticsNode>[]) {
            debugPrint('[dict-browse][flutter-error-detail] $n');
          }
          debugPrint(
            '[dict-browse][flutter-error-stack] '
            '${details.stack.toString().split('\n').take(40).join('\n')}',
          );
        }
      };
      // 断言失败时先把 onError 还回去：否则测试框架报「覆盖了 FlutterError.onError」并挂到
      // 40 分钟超时。
      try {
        final AppModel appModel = await enableFocusNavigation(tester);
        final FocusDriver driver = FocusDriver(tester);
        Future<void> activate(Finder target) async {
          expect(
            await driver.focusWidget(target),
            isTrue,
            reason: '无法聚焦 $target',
          );
          await driver.activate();
        }

        for (int i = 0; i < 120 && !appModel.isInitialised; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }

        final Directory outDir = observeScreenshotDir();
        final File jsonl = File(p.join(outDir.path, 'browse.jsonl'));
        void record(String step, Map<String, Object?> data) {
          final String line = jsonEncode(<String, Object?>{
            'step': step,
            ...data,
          });
          jsonl.writeAsStringSync(
            '$line\n',
            mode: FileMode.append,
            flush: true,
          );
          debugPrint('[dict-browse] $line');
        }

        Future<void> settle([int frames = 10]) async {
          for (int i = 0; i < frames; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
        }

        Future<bool> waitFor(bool Function() ok, {int seconds = 30}) async {
          for (int i = 0; i < seconds * 10; i++) {
            if (ok()) return true;
            await tester.pump(const Duration(milliseconds: 100));
          }
          return ok();
        }

        // ── 1. 导入 ────────────────────────────────────────────────────────
        final Set<String> before = appModel.dictRepo.dictionaries
            .map((Dictionary d) => d.name)
            .toSet();
        final ValueNotifier<String> progress = ValueNotifier<String>('');
        final ValueNotifier<int?> count = ValueNotifier<int?>(null);
        final ValueNotifier<int?> total = ValueNotifier<int?>(null);
        final Stopwatch importClock = Stopwatch()..start();
        await appModel.dictionaryMaintenance.importDictionaryFromDirectory(
          directory: Directory(_dictDir),
          progressNotifier: progress,
          countNotifier: count,
          totalNotifier: total,
          onImportSuccess: () {},
        );
        progress.dispose();
        count.dispose();
        total.dispose();
        final List<Dictionary> added = appModel.dictRepo.dictionaries
            .where((Dictionary d) => !before.contains(d.name))
            .toList();
        record('import', <String, Object?>{
          'added': added.map((Dictionary d) => d.name).toList(),
          'ms': importClock.elapsedMilliseconds,
        });
        expect(added, isNotEmpty);
        final String dict = added.first.name;

        // 索引：导入时建；没建好就等维护服务补建。
        HeadwordIndexState state = HeadwordIndexState.missing;
        for (int i = 0; i < 600; i++) {
          state = (await FushiDicts.headwordStates(<String>[dict]))[dict]!;
          if (state != HeadwordIndexState.missing) break;
          await tester.pump(const Duration(milliseconds: 500));
        }
        record('index', <String, Object?>{'state': state.name});
        expect(state, HeadwordIndexState.ready);

        HomePage.debugSelectTab!(HomeTab.dictionaries);
        expect(
          await waitFor(
            () => find.byType(HomeDictionaryPage).evaluate().isNotEmpty,
          ),
          isTrue,
        );
        DictBrowseSession.lastWideMode = DictionaryPageMode.lookup;
        await settle();

        // ── 2. 查词 → 卡头「在大辞林中翻阅」 ──────────────────────────────────
        final HomeDictionarySearchDebug page =
            tester.state(find.byType(HomeDictionaryPage))
                as HomeDictionarySearchDebug;
        await page.debugSearch(_word).timeout(const Duration(seconds: 60));
        final Finder lookupView = find.byWidgetPredicate(
          (Widget w) =>
              w is DictionaryPopupWebView &&
              w.article == null &&
              w.host.browse != null &&
              w.result.searchTerm == _word,
        );
        final bool lookupShown = await waitFor(
          () => lookupView.evaluate().isNotEmpty,
        );
        if (!lookupShown) {
          // 诊断：屏上有哪些查词 WebView、哪些滚动条的控制器挂了多个位置。
          for (final Element e
              in find.byType(DictionaryPopupWebView).evaluate()) {
            final DictionaryPopupWebView w = e.widget as DictionaryPopupWebView;
            debugPrint(
              '[dict-browse][diag] webview article=${w.article != null} '
              'bridge=${w.host.browse != null} term=${w.result.searchTerm} '
              'entries=${w.result.entries.length}',
            );
          }
          for (final Element e
              in find
                  .byWidgetPredicate((Widget w) => w is RawScrollbar)
                  .evaluate()) {
            final ScrollController? c = (e.widget as RawScrollbar).controller;
            final int n = c?.positions.length ?? -1;
            if (n <= 1) continue;
            final List<String> chain = <String>[];
            e.visitAncestorElements((Element a) {
              final String name = a.widget.runtimeType.toString();
              if (!name.startsWith('_') && chain.length < 40) chain.add(name);
              return true;
            });
            debugPrint(
              '[dict-browse][diag] scrollbar positions=$n '
              'chain=${chain.join(' < ')}',
            );
          }
          debugPrint(
            '[dict-browse][diag] page=${find.byType(HomeDictionaryPage).evaluate().length} '
            'mode=${DictBrowseSession.lastWideMode}',
          );
          await captureFlutterFrame(tester, 'b4-00-diag', settle: false);
          for (final Dictionary d in appModel.dictRepo.dictionaries) {
            debugPrint(
              '[dict-browse][diag] dict name=${d.name} type=${d.type} '
              'format=${d.formatKey} mdict=${MdictFormat.instance.uniqueKey}',
            );
          }
          try {
            debugPrint(
              '[dict-browse][diag] states='
              '${await const FushiDictsBrowseEngine().states(<String>[dict])}',
            );
          } on Object catch (e) {
            debugPrint('[dict-browse][diag] states threw $e');
          }
        }
        expect(lookupShown, isTrue);
        final DictionaryPopupWebViewState lookupState = tester.state(
          lookupView.first,
        );
        Map<String, Object?> bridge = <String, Object?>{};
        for (int i = 0; i < 100; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          final Object? raw = await lookupState.debugEval(
            'JSON.stringify({open: document.querySelectorAll(".fushi-browse-open").length, '
            'more: document.querySelectorAll(".fushi-browse-more .fushi-browse-chip").length, '
            'label: (document.querySelector(".fushi-browse-open")||{}).textContent || ""})',
          );
          if (raw is String) bridge = jsonDecode(raw) as Map<String, Object?>;
          if ((bridge['open'] as num? ?? 0) > 0 &&
              (bridge['more'] as num? ?? 0) > 0) {
            break;
          }
        }
        record('lookup-bridge', bridge);
        expect(bridge['open'] as num? ?? 0, greaterThan(0));
        await captureFlutterFrame(tester, 'b4-01-lookup', settle: false);
        await captureWebViewWith(
          'b4-01-lookup-webview',
          _png(lookupState.debugCaptureWebView),
        );

        await lookupState.debugEval(
          'document.querySelector(".fushi-browse-open").click(); "ok"',
        );
        final Finder wide = find.byKey(
          const ValueKey<String>('dict_browse_wide'),
        );
        expect(await waitFor(() => wide.evaluate().isNotEmpty), isTrue);
        final Finder articleView = find.byWidgetPredicate(
          (Widget w) => w is DictionaryPopupWebView && w.article != null,
        );
        expect(await waitFor(() => articleView.evaluate().isNotEmpty), isTrue);
        await settle(40);

        Future<Map<String, Object?>> articleProbe() async {
          final DictionaryPopupWebViewState s = tester.state(articleView.first);
          final Object? raw = await s.debugEval(
            'JSON.stringify({article: window.__fushiArticle || null, '
            'frames: document.querySelectorAll("iframe.dict-script-sandbox").length, '
            'headers: Array.prototype.slice.call(document.querySelectorAll(".entry-header"))'
            '.filter(function(h){return h.offsetParent!==null;}).length, '
            'scrollWidth: (document.getElementById("entries-container")||{}).scrollWidth || 0, '
            'clientWidth: (document.getElementById("entries-container")||{}).clientWidth || 0, '
            'frameInfo: Array.prototype.slice.call(document.querySelectorAll("iframe")).map(function(fr){'
            'var r=fr.getBoundingClientRect();return {w:Math.round(r.width),h:Math.round(r.height),top:Math.round(r.top),v:fr.hasAttribute("data-vertical"),'
            'css:fr.style.cssText.slice(0,200),srcdoc:(fr.getAttribute("srcdoc")||"").length,'
            'parentText:((fr.parentElement||{}).textContent||"").trim().length,'
            'parentKids:(fr.parentElement||{children:[]}).children.length};}), '
            'containerText: ((document.getElementById("entries-container")||{}).innerText||"").trim().slice(0,120), '
            'notice: (document.getElementById("fushi-article-empty")||{}).textContent||null, '
            'records: document.querySelectorAll(".glossary-content").length, '
            'emptyRecords: document.querySelectorAll("[data-fushi-empty-record]").length, '
            'shownFrames: Array.prototype.slice.call(document.querySelectorAll("iframe.dict-script-sandbox"))'
            '.filter(function(fr){return fr.getBoundingClientRect().height>0;}).length, '
            'viewport: [window.innerWidth, window.innerHeight, document.documentElement.scrollHeight], '
            'links: (function(){var out=[];Array.prototype.slice.call(document.querySelectorAll("iframe")).forEach(function(fr){'
            'var d=new DOMParser().parseFromString(fr.getAttribute("srcdoc")||"","text/html");'
            'Array.prototype.slice.call(d.querySelectorAll("a[href]")).forEach(function(a){var h=a.getAttribute("href");'
            'if(/^(entry|bword):/i.test(h)&&out.length<40)out.push([h,(a.textContent||"").trim().slice(0,40)]);});});return out;})()})',
          );
          return raw is String
              ? jsonDecode(raw) as Map<String, Object?>
              : <String, Object?>{};
        }

        Future<void> shot(String name) async {
          await settle(15);
          await captureFlutterFrame(tester, name, settle: false);
          final DictionaryPopupWebViewState s = tester.state(articleView.first);
          await captureWebViewWith(
            '$name-article',
            _png(s.debugCaptureWebView),
          );
        }

        // D18：占位记录（判空）收起；一个键下全空时阅读区出一行提示，不留空白页。
        Future<Map<String, Object?>> waitReadable() async {
          Map<String, Object?> p = await articleProbe();
          for (int i = 0; i < 40; i++) {
            if (p['notice'] != null || ((p['shownFrames'] as int?) ?? 0) > 0) {
              break;
            }
            await tester.pump(const Duration(milliseconds: 250));
            p = await articleProbe();
          }
          return p;
        }

        final DictionaryPopupWebView article0 = tester.widget(
          articleView.first,
        );
        final Map<String, Object?> open0 = await waitReadable();
        record('browse-open', <String, Object?>{
          'title': article0.result.searchTerm,
          ...open0,
        });
        expect(
          open0['notice'] != null || ((open0['shownFrames'] as int?) ?? 0) > 0,
          isTrue,
          reason: 'reader must not be blank: $open0',
        );
        await shot('b4-02-browse-candidates');

        // ── 3. 下一条 / 上一条 ─────────────────────────────────────────────
        String currentKey() =>
            (tester.widget(articleView.first) as DictionaryPopupWebView)
                .result
                .searchTerm;
        final String first = currentKey();
        await activate(find.byKey(const ValueKey<String>('dict_browse_next')));
        expect(await waitFor(() => currentKey() != first), isTrue);
        final Map<String, Object?> next0 = await waitReadable();
        record('next', <String, Object?>{
          'from': first,
          'to': currentKey(),
          'notice': next0['notice'],
          'records': next0['records'],
          'emptyRecords': next0['emptyRecords'],
          'shownFrames': next0['shownFrames'],
        });
        expect(
          next0['notice'] != null || ((next0['shownFrames'] as int?) ?? 0) > 0,
          isTrue,
          reason: 'reader must not be blank: $next0',
        );
        await shot('b4-03-next');
        final String second = currentKey();
        await activate(find.byKey(const ValueKey<String>('dict_browse_prev')));
        expect(await waitFor(() => currentKey() != second), isTrue);
        record('prev', <String, Object?>{'from': second, 'to': currentKey()});
        await shot('b4-04-prev');

        // ── 3b. 有正文的记录真能在阅读区显示（きく / き・く 在大辞林里只有占位记录）：
        //     依次点检索结果，直到某条渲染出可见正文 ─────────────────────────────
        final Finder rows = find.byWidgetPredicate(
          (Widget w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('dict_browse_row:'),
        );
        final List<Map<String, Object?>> tried = <Map<String, Object?>>[];
        Map<String, Object?>? bodyProbe;
        for (int i = 0; i < 12 && bodyProbe == null; i++) {
          if (rows.evaluate().length <= i) break;
          final Finder row = rows.at(i);
          await tester.ensureVisible(row);
          await settle(5);
          await activate(row);
          await settle(10);
          final Map<String, Object?> p = await waitReadable();
          tried.add(<String, Object?>{
            'key': currentKey(),
            'notice': p['notice'],
            'records': p['records'],
            'emptyRecords': p['emptyRecords'],
            'shownFrames': p['shownFrames'],
          });
          if (p['notice'] == null && ((p['shownFrames'] as int?) ?? 0) > 0) {
            bodyProbe = p;
          }
        }
        record('body', <String, Object?>{
          'tried': tried,
          'frameInfo': bodyProbe?['frameInfo'],
        });
        expect(
          bodyProbe,
          isNotNull,
          reason: 'no result row rendered a body: $tried',
        );
        await shot('b4-05-body');
        // 竖排要在有正文的这一条上看（きく 是全空记录，只有提示）。
        final String bodyKey = currentKey();

        // ── 4. 正文 entry:// 跳转（链接在沙箱 iframe 里，宿主读不到其 DOM：从 srcdoc 取一条
        //     指向别的键的链接，经与沙箱点链接同一条桥 onEntryLink 交给 Dart 路由）────────
        final Map<String, Object?> probe = await articleProbe();
        final List<Object?> links =
            (probe['links'] as List<Object?>?) ?? const [];
        final String here = currentKey();
        String? href;
        String? text;
        for (final Object? l in links) {
          final List<Object?> pair = l! as List<Object?>;
          final String h = pair[0]! as String;
          final String body = Uri.decodeFull(
            h.replaceFirst(
              RegExp(r'^(entry|bword):/*', caseSensitive: false),
              '',
            ),
          ).split('#').first;
          if (body.isNotEmpty && body != here && !body.startsWith(':')) {
            href = h;
            text = pair[1] as String?;
            break;
          }
        }
        record('entry-link-candidates', <String, Object?>{
          'count': links.length,
          'picked': href,
        });
        if (href != null) {
          final DictionaryPopupWebViewState s = tester.state(articleView.first);
          await s.debugEval(
            'window.flutter_inappwebview.callHandler("onEntryLink", '
            '${jsonEncode(href)}, ${jsonEncode(text ?? '')}, {x: 10, y: 10, width: 20, height: 20}); "ok"',
          );
          expect(await waitFor(() => currentKey() != here), isTrue);
          record('entry-jump', <String, Object?>{
            'href': href,
            'from': here,
            'to': currentKey(),
          });
          await shot('b4-05-entry-jump');
        }

        // ── 5. 划词 → 现有查词弹窗 ─────────────────────────────────────────
        final int before5 = find
            .byType(DictionaryPopupWebView)
            .evaluate()
            .length;
        {
          final DictionaryPopupWebViewState s = tester.state(articleView.first);
          await s.debugEval(
            'window.flutter_inappwebview.callHandler("textSelected", "菊", '
            '{x: 200, y: 120, width: 18, height: 18}, [], ""); "ok"',
          );
        }
        final Finder popupView = find.byWidgetPredicate(
          (Widget w) =>
              w is DictionaryPopupWebView &&
              w.article == null &&
              w.result.searchTerm == '菊',
        );
        final bool popupShown = await waitFor(
          () => popupView.evaluate().isNotEmpty,
          seconds: 30,
        );
        await settle(30);
        record('selection-popup', <String, Object?>{
          'shown': popupShown,
          'webViewsBefore': before5,
          'webViewsAfter': find
              .byType(DictionaryPopupWebView)
              .evaluate()
              .length,
        });
        await captureFlutterFrame(
          tester,
          'b4-06-selection-popup',
          settle: false,
        );
        if (popupShown) {
          final DictionaryPopupWebViewState ps = tester.state(popupView.first);
          await captureWebViewWith(
            'b4-06-selection-popup-webview',
            _png(ps.debugCaptureWebView),
          );
          final Object? raw = await ps.debugEval(
            'JSON.stringify({open: document.querySelectorAll(".fushi-browse-open").length})',
          );
          record('popup-browse-button', <String, Object?>{'raw': raw});
        }
        // 关弹窗：Esc。
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settle(10);

        // ── 6. 索引 → 付録 ────────────────────────────────────────────────
        await activate(
          find.byKey(const ValueKey<String>('dict_browse_nav:catalog')),
        );
        await settle(20);
        final Finder appendix = find.byWidgetPredicate(
          (Widget w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith(
                'dict_browse_appendix:',
              ),
        );
        await waitFor(() => appendix.evaluate().isNotEmpty, seconds: 20);
        record('index', <String, Object?>{
          'appendixGroups': appendix.evaluate().length,
        });
        await captureFlutterFrame(tester, 'b4-07-index', settle: false);
        if (appendix.evaluate().isNotEmpty) {
          await tester.ensureVisible(appendix.first);
          final String beforeKey = currentKey();
          await activate(appendix.first);
          await waitFor(() => currentKey() != beforeKey);
          record('appendix', <String, Object?>{
            'key': currentKey(),
            ...await articleProbe(),
          });
          await shot('b4-08-appendix');
        }

        // ── 7. 竖排 ───────────────────────────────────────────────────────
        await activate(
          find.byKey(const ValueKey<String>('dict_browse_nav:search')),
        );
        await settle(10);
        await activate(
          find.byKey(ValueKey<String>('dict_browse_row:$dict:$bodyKey')).first,
        );
        await settle(30);
        // 词典声明竖排的（明鏡 / 大辞林）打开就是竖排，再点按钮反而切回横排。
        final bool declaredVertical = (await FushiDicts.headwordTraits(<String>[
          dict,
        ]))[dict]!.vertical;
        if (!declaredVertical) {
          await activate(
            find.byKey(const ValueKey<String>('dict_browse_reader_vertical')),
          );
        }
        await settle(40);
        final Map<String, Object?> vertical = await waitReadable();
        record('vertical', <String, Object?>{'key': currentKey(), ...vertical});
        // 竖排正文真的画出来，且 frame 占满阅读区高度、不是一条矮带。
        final List<Object?> vFrames =
            (vertical['frameInfo'] as List<Object?>?) ?? const <Object?>[];
        final int viewportH =
            ((vertical['viewport'] as List<Object?>?)?[1] as int?) ?? 0;
        expect(
          vFrames.any((Object? f) {
            final Map<String, Object?> m = f! as Map<String, Object?>;
            return m['v'] == true && ((m['h'] as int?) ?? 0) * 2 >= viewportH;
          }),
          isTrue,
          reason: 'vertical body must fill the reader height: $vertical',
        );
        await shot('b4-09-vertical');
        {
          final DictionaryPopupWebViewState s = tester.state(articleView.first);
          s.articlePage(forward: true);
        }
        await settle(10);
        await shot('b4-10-vertical-paged');
        await appModel.prefsRepo.setDictBrowseVertical(
          dict,
          declaredVertical,
          declared: declaredVertical,
        );

        record('flutter-errors', <String, Object?>{'errors': flutterErrors});
      } finally {
        FlutterError.onError = testErrorHandler;
      }
    },
  );
}
