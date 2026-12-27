import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show FlutterExceptionHandler;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/dictionary_page_mode.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_controller.dart';
import 'package:fushi/src/pages/implementations/dict_browse/dict_browse_view.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:window_manager/window_manager.dart';

import 'helpers/focus_driver.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// 逐本导入一批 MDX 并在翻阅里走一遍：词头检索 → 正文（横排 / 声明竖排）→ 每个检索分栏
/// 打开一条看有没有滚到位 → 正文里的 `entry://` 链接 → 附录第一页 → 关于；测完删掉这本
/// 再导下一本（不占盘）。结果写 `survey.jsonl`，每步抓图。
///
/// `FUSHI_DICT_SURVEY`：`目录|检索词`，多本用 `;` 分开；`目录|检索词|keep` 测完留着，
/// 后面的词典就与它并排（检索结果分组、跳转列）。
const String _survey = String.fromEnvironment('FUSHI_DICT_SURVEY');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'dictionary browse survey',
    skip: _survey.isEmpty,
    timeout: const Timeout(Duration(minutes: 60)),
    (WidgetTester tester) async {
      final FlutterExceptionHandler? testErrorHandler = FlutterError.onError;
      addTearDown(() => FlutterError.onError = testErrorHandler);
      await launchFushiTestApp();
      expect(await waitForHome(tester), isTrue);
      final List<String> flutterErrors = <String>[];
      FlutterError.onError = (FlutterErrorDetails details) {
        flutterErrors.add(details.exceptionAsString().split('\n').first);
        debugPrint(
          '[survey][flutter-error] ${details.exceptionAsString()}\n'
          '${details.stack.toString().split('\n').take(12).join('\n')}',
        );
      };
      final List<String> problems = <String>[];
      try {
        final AppModel appModel = await enableFocusNavigation(tester);
        for (int i = 0; i < 120 && !appModel.isInitialised; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        final FocusDriver driver = FocusDriver(tester);
        final File jsonl = File(
          p.join(observeScreenshotDir().path, 'survey.jsonl'),
        );
        void record(String dict, String step, Map<String, Object?> data) {
          final String line = jsonEncode(<String, Object?>{
            'dict': dict,
            'step': step,
            ...data,
          });
          jsonl.writeAsStringSync(
            '$line\n',
            mode: FileMode.append,
            flush: true,
          );
          debugPrint('[survey] $line');
        }

        Future<void> settle([int frames = 10]) async {
          for (int i = 0; i < frames; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
        }

        Future<bool> waitFor(bool Function() ok, {int seconds = 20}) async {
          for (int i = 0; i < seconds * 10; i++) {
            if (ok()) return true;
            await tester.pump(const Duration(milliseconds: 100));
          }
          return ok();
        }

        final Finder articleView = find.byWidgetPredicate(
          (Widget w) => w is DictionaryPopupWebView && w.article != null,
        );

        /// 阅读区的正文画出来了没有，以及它的大小、方向、滚动位置。
        /// 声明竖排的等到正文报出竖排为止（方向要排版完才知道）。
        Future<Map<String, Object?>> probe({bool vertical = false}) async {
          Map<String, Object?> out = <String, Object?>{};
          for (int i = 0; i < 40; i++) {
            await tester.pump(const Duration(milliseconds: 250));
            if (articleView.evaluate().isEmpty) continue;
            final DictionaryPopupWebViewState s = tester.state(
              articleView.first,
            );
            final Object? raw = await s.debugEval(r'''
JSON.stringify((function () {
  var c = document.getElementById("entries-container") || {};
  var frames = Array.prototype.slice.call(document.querySelectorAll("iframe.dict-script-sandbox"));
  var links = [];
  frames.forEach(function (fr) {
    var d = new DOMParser().parseFromString(fr.getAttribute("srcdoc") || "", "text/html");
    Array.prototype.slice.call(d.querySelectorAll("a[href]")).forEach(function (a) {
      var h = a.getAttribute("href");
      if (/^(entry|bword):/i.test(h) && links.length < 200) links.push([h, (a.textContent || "").trim().slice(0, 40)]);
    });
  });
  return {
    frames: frames.map(function (fr) {
      var r = fr.getBoundingClientRect();
      return { w: Math.round(r.width), h: Math.round(r.height), top: Math.round(r.top),
        v: fr.hasAttribute("data-vertical"), kb: Math.round((fr.getAttribute("srcdoc") || "").length / 1024) };
    }),
    text: (c.innerText || "").trim().slice(0, 60),
    scroll: Math.round(Math.max(window.scrollY, c.scrollTop || 0)),
    view: [window.innerWidth, window.innerHeight],
    links: links
  };
})())''');
            if (raw is! String) continue;
            out = jsonDecode(raw) as Map<String, Object?>;
            final List<Object?> frames = out['frames']! as List<Object?>;
            if (frames.any(
              (Object? f) =>
                  ((f! as Map<String, Object?>)['h']! as int) > 0 &&
                  (!vertical || (f as Map<String, Object?>)['v'] == true),
            )) {
              break;
            }
          }
          return out;
        }

        Future<void> shot(String name) async {
          await settle(12);
          await captureFlutterFrame(tester, name, settle: false);
          if (articleView.evaluate().isEmpty) return;
          final DictionaryPopupWebViewState s = tester.state(articleView.first);
          await captureWebViewWith('$name-article', () async {
            final List<int>? bytes = await s.debugCaptureWebView();
            return bytes == null ? null : Uint8List.fromList(bytes);
          });
        }

        HomePage.debugSelectTab!(HomeTab.dictionaries);
        DictBrowseSession.lastWideMode = DictionaryPageMode.browse;

        for (final String item in _survey.split(';')) {
          final List<String> parts = item.split('|');
          final String id = p.basename(parts[0]);
          final String word = parts[1];
          final Set<String> before = <String>{
            for (final Dictionary d in appModel.dictRepo.dictionaries) d.name,
          };
          final ValueNotifier<String> progress = ValueNotifier<String>('');
          final ValueNotifier<int?> count = ValueNotifier<int?>(null);
          final ValueNotifier<int?> total = ValueNotifier<int?>(null);
          final Stopwatch clock = Stopwatch()..start();
          await appModel.dictionaryMaintenance.importDictionaryFromDirectory(
            directory: Directory(parts[0]),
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
          if (added.isEmpty) {
            problems.add('$id: import failed');
            record(id, 'import', <String, Object?>{'failed': true});
            continue;
          }
          final String dict = added.first.name;
          await settle(20);
          await waitFor(
            () => find.byType(DictBrowseWideView).evaluate().isNotEmpty,
          );
          final DictBrowseSession session = tester
              .widget<DictBrowseWideView>(find.byType(DictBrowseWideView))
              .session;
          final DictBrowseController c = session.controller;
          await session.refresh();
          await waitFor(() => c.stateOf(dict) == HeadwordIndexState.ready);
          final HeadwordTraits traits = c.traitsOf(dict);
          record(id, 'import', <String, Object?>{
            'name': dict,
            'ms': clock.elapsedMilliseconds,
            'category': session.groups.category,
            'scopes': <String>[
              for (final HeadwordScope s in traits.scopes) s.name,
            ],
            'vertical': traits.vertical,
          });

          // 词头检索 → 正文。
          c
            ..setPanel(DictBrowsePanel.search)
            ..setScope(HeadwordScope.headword)
            ..setMatch(HeadwordMatch.prefix);
          final (String, HeadwordRow)? hit = await c.submitQuery(word);
          await settle();
          if (hit == null) {
            problems.add('$id: "$word" not found');
          } else {
            await c.openRow(hit.$1, hit.$2);
          }
          final Map<String, Object?> body = await probe(
            vertical: traits.vertical,
          );
          final List<Object?> links =
              (body.remove('links') as List<Object?>?) ?? const <Object?>[];
          record(id, 'body', <String, Object?>{
            'rows': <String>[
              for (final HeadwordGroup g in c.groups)
                for (final HeadwordRow r in g.rows.take(8)) r.label,
            ],
            'total': c.groups.isEmpty ? 0 : c.groups.first.total,
            'links': links.length,
            ...body,
          });
          final List<Object?> frames =
              (body['frames'] as List<Object?>?) ?? const <Object?>[];
          if (!frames.any(
            (Object? f) =>
                ((f! as Map<String, Object?>)['h']! as int) > 0 &&
                (f as Map<String, Object?>)['v'] == traits.vertical,
          )) {
            problems.add('$id: body not shown as declared: $frames');
          }
          await shot('$id-1-body');

          // 正文里的链接：取几条不同的逐个跟（与沙箱点链接同一个路由），跳完后退。
          final DictBrowseLocation? home = c.article?.location;
          final Map<String, int> outcomes = <String, int>{};
          final List<String> dead = <String>[];
          final Set<String> seen = <String>{};
          for (final Object? l in links) {
            final String href = (l! as List<Object?>)[0]! as String;
            if (!seen.add(href) || seen.length > 25) continue;
            final DictBrowseLinkOutcome o = await c.followLink(href);
            final String kind = o.runtimeType.toString();
            outcomes[kind] = (outcomes[kind] ?? 0) + 1;
            if (o is DictBrowseLinkUnresolved ||
                (o is DictBrowseLinkOpened &&
                    (c.article?.records.isEmpty ?? true))) {
              dead.add(href);
            }
            if (c.canGoBack) await c.back();
          }
          record(id, 'links', <String, Object?>{
            'outcomes': outcomes,
            'dead': dead,
            'backHome': c.article?.location == home,
          });
          if (dead.isNotEmpty) problems.add('$id: dead links $dead');

          // 每个检索分栏：取第一条打开，看有没有滚到那一句。
          for (final HeadwordScope scope in c.availableScopes) {
            if (scope == HeadwordScope.headword) continue;
            c
              ..setPanel(DictBrowsePanel.search)
              ..setQuery(word)
              ..setScope(scope);
            await waitFor(() => !c.searching);
            await settle();
            final List<HeadwordRow> rows = <HeadwordRow>[
              for (final HeadwordGroup g in c.groups) ...g.rows,
            ];
            HeadwordRow? target;
            for (final HeadwordRow r in rows) {
              if (r.anchor != null) target = r;
            }
            target ??= rows.isEmpty ? null : rows.last;
            Map<String, Object?> at = <String, Object?>{};
            if (target != null) {
              await c.openRow(dict, target);
              at = await probe();
              await settle(10);
              at = await probe();
              at.remove('links');
              if (c.article?.records.isEmpty ?? true) {
                problems.add('$id: ${scope.name} row opens nothing: $target');
              }
            }
            record(id, 'scope-${scope.name}', <String, Object?>{
              'total': c.groups.isEmpty ? 0 : c.groups.first.total,
              'rows': <String>[
                for (final HeadwordRow r in rows.take(6))
                  '${r.text} <${r.key}#${r.anchor}>',
              ],
              'opened': target == null
                  ? null
                  : '${target.text} <${target.key}#${target.anchor}>',
              ...at,
            });
            await shot('$id-2-${scope.name}');
          }
          c.setScope(HeadwordScope.headword);

          // 附录与关于。
          c
            ..setPanel(DictBrowsePanel.catalog)
            ..setIndexDictionary(dict);
          await waitFor(() => !c.indexLoading && c.sections.isNotEmpty);
          await shot('$id-3-index');
          // 每段头几个词头：看显示的字和分段对不对。
          final Map<String, List<String>> heads = <String, List<String>>{};
          for (final HeadwordSection s in c.sections.take(60)) {
            final List<HeadwordRow> rows = await FushiDicts.headwordWindow(
              dict,
              s.startRank,
              before: 0,
              after: 2,
            );
            heads[s.bucket] = <String>[
              for (final HeadwordRow r in rows) r.label,
            ];
          }
          record(id, 'index', <String, Object?>{
            'heads': heads,
            'sections': <String>[
              for (final HeadwordSection s in c.sections)
                '${s.bucket}:${s.count}',
            ],
            'appendix': c.specialKeys.length,
            'appendixNames': <String>[
              for (final SpecialKeyGroup g in c.specialKeys.take(8))
                DictBrowseController.specialGroupLabel(g.name),
            ],
            'about': c.description?.length,
          });
          if (c.specialKeys.isNotEmpty) {
            await c.openSpecial(dict, c.specialKeys.first.pages.first);
            final Map<String, Object?> page = await probe();
            final int pageLinks =
                (page.remove('links') as List<Object?>?)?.length ?? 0;
            record(id, 'appendix', <String, Object?>{
              'links': pageLinks,
              ...page,
            });
            await shot('$id-4-appendix');
          }
          // 指定的页（`key:原始键`）：逐张截图。
          for (final (int n, String part) in parts.skip(2).indexed) {
            if (!part.startsWith('key:')) continue;
            await c.openHeadword(dict, part.substring(4));
            record(id, 'page', await probe());
            await shot('$id-7-page$n');
          }

          // 焦点也到得了底部条与分类（键盘用户）。
          c.setPanel(DictBrowsePanel.search);
          await settle();
          record(id, 'focus', <String, Object?>{
            'matchButton': await driver.focusWidget(
              find.byKey(const ValueKey<String>('dict_browse_match_button')),
            ),
          });
          // 切换词条时连拍正文：看有没有一闪而过的底色、替代字体。
          final List<HeadwordGroup> groups = c.groups
              .where((HeadwordGroup g) => g.dictionaryName == dict)
              .toList();
          if (groups.isNotEmpty) {
            for (final HeadwordRow row in groups.first.rows.take(2)) {
              final Stopwatch since = Stopwatch()..start();
              final Future<void> opening = c.openRow(dict, row);
              final List<int> at = <int>[];
              for (int i = 0; i < 14; i++) {
                await tester.pump(const Duration(milliseconds: 16));
                if (articleView.evaluate().isEmpty) continue;
                final DictionaryPopupWebViewState s = tester.state(
                  articleView.first,
                );
                final List<int>? bytes = await s.debugCaptureWebView();
                if (bytes == null) continue;
                at.add(since.elapsedMilliseconds);
                File(
                  p.join(
                    observeScreenshotDir().path,
                    '$id-5-switch-${row.rank}-${i.toString().padLeft(2, '0')}.png',
                  ),
                ).writeAsBytesSync(bytes);
              }
              await opening;
              record(id, 'switch', <String, Object?>{'key': row.key, 'at': at});
            }
            // 同样切换，不截图：正文空白了多久（页面里逐帧看）。
            final DictionaryPopupWebViewState s = tester.state(
              articleView.first,
            );
            for (final HeadwordRow row in groups.first.rows.take(6)) {
              await s.debugEval(r'''
(() => {
  const t0 = performance.now(), log = [];
  let last = null;
  window.__surveyBlank = log;
  // 时间花在哪：宿主推来（hold）→ frame 挂上 → frame 的每条消息 / 每次桥调用 → 亮出。
  const mark = (name) => log.push([Math.round(performance.now() - t0), name]);
  if (!window.__surveyHooked) {
    window.__surveyHooked = true;
    const hold = window.__fushiArticleHold;
    window.__fushiArticleHold = function () { window.__surveyMark('push'); return hold.apply(this, arguments); };
    const bridge = window.flutter_inappwebview, call = bridge.callHandler;
    bridge.callHandler = function (name, arg) {
      const label = name + ' ' + String((arg && arg.url) || '').slice(-28);
      window.__surveyMark('>' + label);
      const result = call.apply(this, arguments);
      if (result && result.then) result.then(() => window.__surveyMark('<' + label), () => {});
      return result;
    };
    addEventListener('message', (e) => {
      const d = e.data || {};
      if (d.type) window.__surveyMark('msg:' + d.type + (d.url ? ' ' + String(d.url).slice(-28) : ''));
    }, true);
    new MutationObserver((list) => {
      for (const m of list) for (const n of m.addedNodes) {
        if (n.nodeName === 'IFRAME') window.__surveyMark('frame ' + Math.round((n.srcdoc || '').length / 1024) + 'KB');
      }
    }).observe(document.body, { childList: true, subtree: true });
    new PerformanceObserver((list) => {
      for (const e of list.getEntries()) window.__surveyMark('longtask ' + Math.round(e.duration));
    }).observe({ entryTypes: ['longtask'] });
  }
  window.__surveyMark = mark;
  let ticks = 0;
  const timer = setInterval(() => {
    ticks++;
    const now = Math.round(performance.now() - t0);
    const nodes = [...document.querySelectorAll('#entries-container iframe, #entries-container .glossary-content')];
    const on = nodes.filter((n) => getComputedStyle(n).visibility === 'visible' && n.getBoundingClientRect().height > 0)
      .map((n) => n.tagName).join('+');
    if (on !== last) { log.push([now, on]); last = on; }
    if (now >= 1800) { clearInterval(timer); log.push([now, 'ticks=' + ticks]); }
  }, 5);
  return '';
})()
''');
              final Stopwatch since = Stopwatch()..start();
              await c.openRow(dict, row);
              final int opened = since.elapsedMilliseconds;
              await settle(20);
              record(id, 'blank', <String, Object?>{
                'key': row.key,
                'opened': opened,
                'log': await s.debugEval(
                  'JSON.stringify(window.__surveyBlank)',
                ),
              });
            }
          }
          // 窄屏：顶部的分类与检索栏。
          final Size original = await windowManager.getSize();
          await windowManager.setSize(const Size(430, 900));
          await settle(20);
          await captureFlutterFrame(tester, '$id-6-narrow', settle: false);
          await driver.focusWidget(
            find.byKey(
              const ValueKey<String>('dict_browse_compact_article_close'),
            ),
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await settle(20);
          await captureFlutterFrame(tester, '$id-6-narrow-list', settle: false);
          await windowManager.setSize(original);
          await settle(20);
          if (parts.skip(2).contains('keep')) continue;
          await appModel.dictionaryMaintenance.deleteDictionary(added.first);
          await settle(20);
        }
        record('all', 'summary', <String, Object?>{
          'problems': problems,
          'flutterErrors': flutterErrors,
        });
      } finally {
        FlutterError.onError = testErrorHandler;
      }
      expect(problems, isEmpty);
      expect(flutterErrors, isEmpty);
      expect(find.byType(HomeDictionaryPage), findsOneWidget);
    },
  );
}
