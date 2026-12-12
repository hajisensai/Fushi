import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show FlutterExceptionHandler;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/dictionary_webview_media.dart'
    show dictionaryMediaWebResourceResponse;
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show Dictionary, JapaneseLanguage;
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/focus_driver.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// 词典渲染巡检（录制装置）：把一批本地词典目录逐本导入**隔离测试根**里的真
/// Fushi，每次只启用刚导入的那一本，在查词页用生产查词路径查清单里的词，抓结果区
/// WebView 的真实像素，并从同一份 DOM 取一组体检数据（图片 / 样式表 / 字体 / 音频
/// 链接 / 只剩脚本占位的条目……）。只产出证据，不做断言：要回答的是「这批词典在
/// Fushi 里渲染得怎么样」，不是某条回归。
///
/// 清单经 `--dart-define=FUSHI_DICT_SURVEY_MANIFEST=<json 路径>` 传入：
/// ```json
/// {"dictionaries": [
///   {"id": "CCAA23.E", "dir": "D:/dicts/CCAA23.E", "words": ["run", "beau"]}
/// ]}
/// ```
/// `dir` 是含 mdx 的那一层目录（与 `fushi_cli dict import <目录>` 同一入口）。
/// 结果写进 `<evidence>/screenshots/`：每个词一张 `<id>__<n>.png`，逐条追加的
/// `survey.jsonl`（中途崩了也留得住已跑完的部分）。
///
/// 跑法（fushi/ 下，离屏、不抢焦点、数据根与 WebView2 profile 全隔离）：
///   dart tool/heavy.dart -- powershell -ExecutionPolicy Bypass -File \
///     tool/run_windows_itest.ps1 -RunId dict-survey \
///     -DartDefine FUSHI_DICT_SURVEY_MANIFEST=D:/x/manifest.json \
///     integration_test/dict_render_survey_itest.dart
const String _manifestPath = String.fromEnvironment(
  'FUSHI_DICT_SURVEY_MANIFEST',
);

/// 取各释义 iframe 里 <img>/<link> 的完整 URL（srcdoc 经 DOMParser 解实体），并在宿主
/// 文档里用 new Image() 试加载每张图，结果留在 window.__fushiSurveyImg 供下一轮读。
const String _mediaKickJs = r'''JSON.stringify((function () {
  var urls = [], css = [];
  Array.prototype.slice.call(document.querySelectorAll('iframe')).forEach(function (fr) {
    var doc = new DOMParser().parseFromString(fr.getAttribute('srcdoc') || '', 'text/html');
    Array.prototype.slice.call(doc.querySelectorAll('img[src]')).forEach(function (i) {
      var u = i.getAttribute('src'); if (urls.indexOf(u) < 0 && urls.length < 30) urls.push(u);
    });
    Array.prototype.slice.call(doc.querySelectorAll('link[href]')).forEach(function (l) {
      var u = l.getAttribute('href'); if (css.indexOf(u) < 0 && css.length < 10) css.push(u);
    });
  });
  window.__fushiSurveyImg = {};
  urls.forEach(function (u) {
    var im = new Image();
    im.onload = function () { window.__fushiSurveyImg[u] = 'ok ' + im.naturalWidth + 'x' + im.naturalHeight; };
    im.onerror = function () { window.__fushiSurveyImg[u] = 'error'; };
    im.src = u;
  });
  return {imgs: urls, css: css};
})())''';

const String _mediaReadJs =
    r'''JSON.stringify(window.__fushiSurveyImg || {})''';

/// 沙箱 frame 里能不能拿到词典媒体（BUG-6132）。释义沙箱是不透明源、读不到 DOM，
/// 这里照生产沙箱的样子（`sandbox="allow-scripts"` + 同一份 DICT_SANDBOX_CSP）另挂一个
/// 探针 frame，标记里写这本词典的第一份样式表与第一张图（Dart 从原始释义 HTML 里取路径，
/// 用 dict-media.js 同一套改写成 dictmedia:// / image://），**经生产的
/// fushiDictSandboxInlineMedia**（有就用，与 mountDictScriptSandbox 同一条路）处理后作
/// srcdoc。frame 文档解析期（startup）就出结果：样式表是 <link> 时等 load / error，已内联
/// 成 <style> 记 `ok inline`；图等 load / error。修复撤掉时这一步就是原 URL，Windows 上
/// 启动期请求到不了宿主 → error。
const String _sandboxMediaKickJs =
    r'''window.__fushiSandboxKick = null, (async function () {
  var A = window.__fushiSandboxProbeArgs || {};
  var dict = A.dict, cssPath = A.css, imgPath = A.img;
  if (!dict || (!cssPath && !imgPath)) return {css: null, img: null};
  var CSS = cssPath ? 'dictmedia://' + encodeURIComponent(normalizeDictMediaPath(cssPath)) +
    '?dictionary=' + encodeURIComponent(dict) : null;
  var IMG = imgPath ? rewriteDictionaryMediaPath(imgPath, dict) : null;
  window.__fushiSandboxMedia = {};
  if (!window.__fushiSandboxMediaListen) {
    window.__fushiSandboxMediaListen = true;
    window.addEventListener('message', function (e) {
      if (e.data && e.data.__fushiSandboxMedia) window.__fushiSandboxMedia[e.data.k] = e.data.r;
    });
  }
  var body = (CSS ? '<link rel="stylesheet" id="pcss" href="' + CSS.replace(/"/g, '&quot;') + '">' : '') +
    (IMG ? '<img id="pimg" src="' + IMG.replace(/&/g, '&amp;').replace(/"/g, '&quot;') + '">' : '') +
    '<script>function rep(k,r){parent.postMessage({__fushiSandboxMedia:1,k:k,r:r},"*");}' +
    'var l=document.getElementById("pcss");' +
    'if(l){l.onload=function(){rep("startup-css","ok");};l.onerror=function(){rep("startup-css","error");};}' +
    'else if(document.querySelector("style")){rep("startup-css","ok inline "+document.querySelector("style").textContent.length+"ch");}' +
    'var i=document.getElementById("pimg");' +
    'if(i){var d=function(){rep("startup-img",i.naturalWidth?"ok "+i.naturalWidth+"x"+i.naturalHeight+(/^data:/.test(i.src)?" inline":""):"error");};' +
    'if(i.complete)d();else{i.onload=d;i.onerror=d;}}' +
    '<\/script>';
  var t0 = performance.now();
  if (typeof fushiDictSandboxInlineMedia === 'function') body = await fushiDictSandboxInlineMedia(body, dict);
  var inlineMs = Math.round(performance.now() - t0);
  var fr = document.createElement('iframe');
  fr.setAttribute('sandbox', 'allow-scripts');
  fr.setAttribute('csp', DICT_SANDBOX_CSP);
  fr.style.cssText = 'position:fixed;left:-9999px;top:0;width:50px;height:50px;';
  fr.srcdoc = '<!doctype html><html><head><meta http-equiv="Content-Security-Policy" content="' +
    DICT_SANDBOX_CSP + '"></head><body>' + body + '</body></html>';
  document.body.appendChild(fr);
  window.__fushiSandboxMediaFrame = fr;
  return {css: CSS, img: IMG, inlineMs: inlineMs,
    inlined: typeof fushiDictSandboxInlineMedia === 'function'};
})().then(function (r) { window.__fushiSandboxKick = r; },
  function (e) { window.__fushiSandboxKick = {error: String(e)}; }), 1''';

const String _sandboxMediaReadJs = r'''JSON.stringify((function () {
  var r = {kick: window.__fushiSandboxKick || null, result: window.__fushiSandboxMedia || {}};
  if (window.__fushiSandboxMediaFrame) window.__fushiSandboxMediaFrame.remove();
  return r;
})())''';

/// 结果区真实沙箱 frame 是否都已换下静态副本（报出第一个高度即撤，= 词条首屏画出来）；同时数 srcdoc 里还剩
/// 几处 image:// / dictmedia:// 引用。
const String _sandboxReadyJs = r'''JSON.stringify((function () {
  var frames = Array.prototype.slice.call(document.querySelectorAll('iframe.dict-script-sandbox'));
  var refs = 0;
  frames.forEach(function (fr) {
    refs += ((fr.getAttribute('srcdoc') || '').match(/(?:image|dictmedia):\/\//gi) || []).length;
  });
  return {frames: frames.length,
    ready: frames.length > 0 && frames.every(function (fr) { return fr.previousSibling === null; }),
    customRefs: refs};
})())''';

/// 结果区渲染完成后在页面里跑的体检脚本，返回 JSON 字符串。
const String _probeJs = r'''JSON.stringify((function () {
  var c = document.getElementById('entries-container');
  var text = c ? (c.innerText || '') : '';
  var imgs = Array.prototype.slice.call(document.images);
  var broken = imgs.filter(function (i) { return i.complete && i.naturalWidth === 0; })
    .map(function (i) { return (i.getAttribute('src') || '').slice(0, 160); });
  var links = Array.prototype.slice.call(document.querySelectorAll('link[rel~="stylesheet"]'));
  var deadCss = links.filter(function (l) { return !l.sheet; })
    .map(function (l) { return (l.getAttribute('href') || '').slice(0, 160); });
  var fonts = [];
  try { document.fonts.forEach(function (f) { fonts.push(f.family + '=' + f.status); }); } catch (e) {}
  var fontErrors = fonts.filter(function (f) { return /=error$/.test(f); });
  var audio = document.querySelectorAll('a[href^="sound:"], [data-sound], audio, a[href*=".mp3"], a[href*=".aac"], a[href*=".ogg"], a[href*=".spx"]').length;
  var scripts = document.querySelectorAll('script[src]').length;
  var stubs = document.querySelectorAll('[data-mk-search-query]').length;
  var entryLinks = document.querySelectorAll('a[href^="entry:"], a[href^="bword:"]').length;
  var rawTags = (text.match(/<\/?[a-z][a-z0-9-]*[\s>]/gi) || []).length;
  // 释义正文在沙箱 srcdoc iframe 里（不同源，读不到 DOM）：解析 srcdoc 源码统计。
  var frames = Array.prototype.slice.call(document.querySelectorAll('iframe'));
  var f = {frames: frames.length, inlineStyles: 0, linkStylesheets: 0, linkHrefs: [],
    imgs: 0, imgSrcs: [], sound: 0, stubs: 0, scriptSrc: 0, textLength: 0, emptyFrames: 0};
  frames.forEach(function (fr) {
    var s = fr.getAttribute('srcdoc') || '';
    f.inlineStyles += (s.match(/<style[\s>]/gi) || []).length;
    var links = s.match(/<link[^>]*stylesheet[^>]*>/gi) || [];
    f.linkStylesheets += links.length;
    links.forEach(function (l) { var m = l.match(/href="([^"]*)"/i); if (m && f.linkHrefs.length < 8) f.linkHrefs.push(m[1].slice(0, 120)); });
    var imgs = s.match(/<img[^>]*>/gi) || [];
    f.imgs += imgs.length;
    imgs.forEach(function (l) { var m = l.match(/src="([^"]*)"/i); if (m && f.imgSrcs.length < 8) f.imgSrcs.push(m[1].slice(0, 120)); });
    f.sound += (s.match(/sound:\/\//gi) || []).length;
    f.stubs += (s.match(/data-mk-search-query/gi) || []).length;
    f.scriptSrc += (s.match(/<script[^>]*src=/gi) || []).length;
    var t = s.replace(/<style[\s\S]*?<\/style>/gi, '').replace(/<script[\s\S]*?<\/script>/gi, '')
      .replace(/<[^>]+>/g, '').replace(/&[a-z#0-9]+;/gi, ' ').trim();
    f.textLength += t.length;
    if (t.length < 3) f.emptyFrames += 1;
    // 每个沙箱 frame 的实际高度与阅读高度标记（BUG-6136：按视口排版的检索面板不该塌到几十 px）。
    if (!f.sizes) f.sizes = [];
    if (f.sizes.length < 8) f.sizes.push(fr.style.height + (fr.hasAttribute('data-viewport') ? ' viewport' : '') +
      (fr.hasAttribute('data-vertical') ? ' vertical' : ''));
  });
  // 沙箱经桥取的词典脚本（BUG-6136）：取到几份、哪些回了 null。
  var assets = {fetched: 0, missing: []};
  try {
    __dictAssetCache.forEach(function (v, k) {
      assets.fetched += 1;
      if (v === null && assets.missing.length < 10) assets.missing.push(k.slice(0, 160));
    });
  } catch (e) { assets.error = String(e); }
  return {
    frame: f,
    dictAssets: assets,
    textLength: text.trim().length,
    textHead: text.trim().slice(0, 400),
    height: c ? c.scrollHeight : 0,
    images: imgs.length,
    brokenImages: broken.slice(0, 20),
    brokenImageCount: broken.length,
    stylesheets: links.length,
    deadStylesheets: deadCss.slice(0, 20),
    fontErrors: fontErrors.slice(0, 20),
    audioLinks: audio,
    externalScripts: scripts,
    searchStubs: stubs,
    entryLinks: entryLinks,
    rawTagLike: rawTags
  };
})())''';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'dictionary render survey',
    skip: _manifestPath.isEmpty,
    timeout: const Timeout(Duration(hours: 4)),
    (WidgetTester tester) async {
      final Map<String, dynamic> manifest =
          jsonDecode(File(_manifestPath).readAsStringSync())
              as Map<String, dynamic>;
      final List<Map<String, dynamic>> dicts =
          (manifest['dictionaries'] as List<dynamic>)
              .cast<Map<String, dynamic>>();

      final FlutterExceptionHandler? testErrorHandler = FlutterError.onError;
      addTearDown(() => FlutterError.onError = testErrorHandler);
      await launchFushiTestApp();
      expect(await waitForHome(tester), isTrue);
      // 巡检只产出证据：框架层断言（如 debug 专属的 Scrollbar 共用 ScrollController）
      // 记进报告，不让它把整轮录制判死。
      final Map<String, int> flutterErrors = <String, int>{};
      FlutterError.onError = (FlutterErrorDetails details) {
        final String head = details.exceptionAsString().split('\n').first;
        flutterErrors[head] = (flutterErrors[head] ?? 0) + 1;
        debugPrint('[dict-survey][flutter-error] $head');
      };
      final AppModel appModel = await enableFocusNavigation(tester);
      for (int i = 0; i < 120 && !appModel.isInitialised; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }

      HomePage.debugSelectTab!(HomeTab.dictionaries);
      for (
        int i = 0;
        i < 80 && find.byType(HomeDictionaryPage).evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 250));
      }
      expect(find.byType(HomeDictionaryPage), findsOneWidget);

      final Directory outDir = observeScreenshotDir();
      final File jsonl = File(p.join(outDir.path, 'survey.jsonl'));
      void record(Map<String, dynamic> row) {
        jsonl.writeAsStringSync(
          '${jsonEncode(row)}\n',
          mode: FileMode.append,
          flush: true,
        );
        debugPrint('[dict-survey] ${jsonEncode(row)}');
      }

      for (final Map<String, dynamic> spec in dicts) {
        final String id = spec['id'] as String;
        final Directory dir = Directory(spec['dir'] as String);
        // 每个查询：{"q": 查询串, "kind": 原形/变形/惯用句, "expect": 期望词头}
        final List<Map<String, dynamic>> queries =
            (spec['words'] as List<dynamic>).cast<Map<String, dynamic>>();

        // ── 已预导入（Release CLI 导进同一测试根）就直接复用，不在 Debug 构建里重导 ──
        final List<String> preNames =
            ((spec['names'] as List<dynamic>?) ?? const <dynamic>[])
                .cast<String>();
        final List<Dictionary> reused = appModel.dictRepo.dictionaries
            .where((Dictionary d) => preNames.contains(d.name))
            .toList();
        if (preNames.isNotEmpty && reused.length == preNames.length) {
          record(<String, dynamic>{
            'kind': 'import',
            'id': id,
            'ok': true,
            'reused': true,
            'added': preNames,
            'ms': 0,
          });
          await _surveyLookups(tester, appModel, id, reused, queries, record);
          continue;
        }

        // ── 导入：新增的词典 = 导入前后名字集合之差 ──
        final Set<String> before = appModel.dictRepo.dictionaries
            .map((Dictionary d) => d.name)
            .toSet();
        final ValueNotifier<String> progress = ValueNotifier<String>('');
        final ValueNotifier<int?> count = ValueNotifier<int?>(null);
        final ValueNotifier<int?> total = ValueNotifier<int?>(null);
        final Stopwatch importClock = Stopwatch()..start();
        String? importError;
        try {
          await appModel.dictionaryMaintenance.importDictionaryFromDirectory(
            directory: dir,
            progressNotifier: progress,
            countNotifier: count,
            totalNotifier: total,
            onImportSuccess: () {},
          );
        } catch (e) {
          importError = '$e';
        } finally {
          progress.dispose();
          count.dispose();
          total.dispose();
        }
        importClock.stop();
        await tester.pump(const Duration(milliseconds: 300));
        final List<Dictionary> added = appModel.dictRepo.dictionaries
            .where((Dictionary d) => !before.contains(d.name))
            .toList();
        record(<String, dynamic>{
          'kind': 'import',
          'id': id,
          'ok': importError == null && added.isNotEmpty,
          'error': importError,
          'added': added.map((Dictionary d) => d.name).toList(),
          'ms': importClock.elapsedMilliseconds,
        });
        if (added.isEmpty) continue;
        await _surveyLookups(tester, appModel, id, added, queries, record);
      }

      File(p.join(outDir.path, 'survey.jsonl')).writeAsStringSync(
        '${jsonEncode(<String, dynamic>{'kind': 'flutter-errors', 'errors': flutterErrors})}\n',
        mode: FileMode.append,
        flush: true,
      );

      // 全部跑完后把词典开关复原（隔离根随证据目录丢弃，这里只为干净收尾）。
      for (final Dictionary d in appModel.dictRepo.dictionaries) {
        await appModel.dictRepo.setDictionaryHidden(
          d,
          JapaneseLanguage.instance.languageCode,
          false,
        );
      }
    },
  );
}

/// 只启用 [enabled] 这几本，逐个查 [queries]，抓结果区截图并记录词头 / 占位壳 / 体检。
Future<void> _surveyLookups(
  WidgetTester tester,
  AppModel appModel,
  String id,
  List<Dictionary> enabled,
  List<Map<String, dynamic>> queries,
  void Function(Map<String, dynamic>) record,
) async {
  final Directory outDir = observeScreenshotDir();
  final Set<String> enabledNames = enabled
      .map((Dictionary d) => d.name)
      .toSet();
  for (final Dictionary d in appModel.dictRepo.dictionaries) {
    await appModel.dictRepo.setDictionaryHidden(
      d,
      JapaneseLanguage.instance.languageCode,
      !enabledNames.contains(d.name),
    );
  }
  await tester.pump(const Duration(milliseconds: 300));

  for (int w = 0; w < queries.length; w++) {
    final String word = queries[w]['q'] as String;
    final Map<String, dynamic> base = <String, dynamic>{
      'kind': 'lookup',
      'id': id,
      'word': word,
      'queryKind': queries[w]['kind'],
      'expect': queries[w]['expect'],
    };
    final HomeDictionarySearchDebug page =
        tester.state(find.byType(HomeDictionaryPage))
            as HomeDictionarySearchDebug;
    final Stopwatch clock = Stopwatch()..start();
    try {
      await page.debugSearch(word).timeout(const Duration(seconds: 60));
    } catch (e) {
      record(<String, dynamic>{...base, 'error': 'search: $e'});
      continue;
    }
    final Finder popup = find.byWidgetPredicate(
      (Widget widget) =>
          widget is DictionaryPopupWebView && widget.result.searchTerm == word,
    );
    for (int i = 0; i < 40 && popup.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    if (popup.evaluate().isEmpty) {
      record(<String, dynamic>{
        ...base,
        'found': false,
        'ms': clock.elapsedMilliseconds,
      });
      continue;
    }
    final DictionaryPopupWebView widget =
        tester.widget(popup.first) as DictionaryPopupWebView;
    final DictionaryPopupWebViewState state = tester.state(popup.first);
    // 首屏耗时（BUG-6132 前后对比）：从发起查词到结果区每个词典沙箱 frame 都换下静态副本（报出第一个
    // 高度。20 ms 一轮，含一次 debugEval 往返。
    Map<String, dynamic> sandboxReady = <String, dynamic>{};
    int? sandboxReadyMs;
    for (int i = 0; i < 750; i++) {
      final Object? raw = await state.debugEval(_sandboxReadyJs);
      if (raw is String && raw.isNotEmpty) {
        sandboxReady = jsonDecode(raw) as Map<String, dynamic>;
        if (sandboxReady['ready'] == true) {
          sandboxReadyMs = clock.elapsedMilliseconds;
          break;
        }
      }
      await tester.pump(const Duration(milliseconds: 20));
    }
    // 每条释义：词头、是否只是 Monokakido 的 JS 搜索占位壳、正文长度。
    final List<Map<String, dynamic>> entrySummary = widget.result.entries
        .take(30)
        .map(
          (e) => <String, dynamic>{
            'word': e.word,
            'reading': e.reading,
            'dict': e.dictionaryName,
            'stub':
                e.meaning.contains('data-mk-search-query') &&
                e.meaning.length < 600,
            'len': e.meaning.length,
          },
        )
        .toList();

    Map<String, dynamic> probe = <String, dynamic>{};
    for (int i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      final Object? raw = await state.debugEval(_probeJs);
      if (raw is String && raw.isNotEmpty) {
        probe = jsonDecode(raw) as Map<String, dynamic>;
      }
      // 沙箱 frame 挂上后要等它报出第一个高度（0px = 还没报，静态副本还在）：带脚本的
      // 词条冷启动时取脚本、建索引要几秒（BUG-6136 的物書堂检索壳）。
      final List<dynamic> sizes =
          ((probe['frame'] as Map<String, dynamic>?)?['sizes']
              as List<dynamic>?) ??
          const <dynamic>[];
      final bool framesPending = sizes.any(
        (dynamic s) => '$s'.startsWith('0px'),
      );
      if ((probe['textLength'] as num? ?? 0) > 0 &&
          (probe['height'] as num? ?? 0) > 0 &&
          !framesPending) {
        break;
      }
    }
    for (int i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final Object? settled = await state.debugEval(_probeJs);
    if (settled is String && settled.isNotEmpty) {
      probe = jsonDecode(settled) as Map<String, dynamic>;
    }

    // 图片 / 样式表两层分开验：Dart 侧拦截器（与 WebView 拦截请求走的同一个函数）
    // 给不给得出字节；宿主文档里 new Image() 加载得出来与否。
    final Map<String, dynamic> media = <String, dynamic>{};
    try {
      final Object? kick = await state.debugEval(_mediaKickJs);
      if (kick is String && kick.isNotEmpty) {
        final Map<String, dynamic> k = jsonDecode(kick) as Map<String, dynamic>;
        final Map<String, String> dart = <String, String>{};
        for (final Object? u in <Object?>[
          ...(k['imgs'] as List),
          ...(k['css'] as List),
        ]) {
          final String url = u as String;
          try {
            final resp = await dictionaryMediaWebResourceResponse(
              Uri.parse(url),
            );
            dart[url] = resp == null
                ? 'not-media-url'
                : '${resp.statusCode} ${resp.contentType} ${resp.data?.length ?? 0}B';
          } catch (e) {
            dart[url] = 'throw $e';
          }
        }
        for (int i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final Object? read = await state.debugEval(_mediaReadJs);
        media['dart'] = dart;
        media['webview'] = read is String && read.isNotEmpty
            ? jsonDecode(read)
            : null;
      }
    } catch (e) {
      media['error'] = '$e';
    }

    // 沙箱 frame 内部的媒体加载（BUG-6132）：Windows 上曾经宿主能载、沙箱全裂。
    try {
      String? firstRef(RegExp re) {
        for (final e in widget.result.entries) {
          final RegExpMatch? m = re.firstMatch(e.meaning);
          if (m != null) return m.group(1);
        }
        return null;
      }

      final String probeArgs = jsonEncode(<String, Object?>{
        'dict': widget.result.entries.isEmpty
            ? null
            : widget.result.entries.first.dictionaryName,
        'css': firstRef(
          RegExp(
            r'''<link\b[^>]*\bhref=["']([^"']+)["']''',
            caseSensitive: false,
          ),
        ),
        'img': firstRef(
          RegExp(
            r'''<img\b[^>]*\bsrc=["'](?![a-z][a-z0-9+.-]*:|//)([^"']+)["']''',
            caseSensitive: false,
          ),
        ),
      });
      await state.debugEval('window.__fushiSandboxProbeArgs = $probeArgs; 1');
      final Object? kick = await state.debugEval(_sandboxMediaKickJs);
      final Map<String, dynamic> sandbox = <String, dynamic>{
        'probeArgs': jsonDecode(probeArgs),
        'kicked': kick,
      };
      for (int i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final Object? read = await state.debugEval(_sandboxMediaReadJs);
      sandbox['result'] = read is String && read.isNotEmpty
          ? jsonDecode(read)
          : read;
      media['sandbox'] = sandbox;
    } catch (e) {
      media['sandboxError'] = '$e';
    }

    final String shotName =
        '${id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')}__$w.png';
    String? shotPath;
    try {
      final List<int>? png = await state.debugCaptureWebView().timeout(
        const Duration(seconds: 20),
      );
      if (png != null && png.isNotEmpty) {
        final File f = File(p.join(outDir.path, shotName));
        await f.writeAsBytes(png, flush: true);
        shotPath = f.path;
      }
    } catch (_) {}

    record(<String, dynamic>{
      ...base,
      'found': widget.result.entries.isNotEmpty,
      'entries': widget.result.entries.length,
      'entrySummary': entrySummary,
      'ms': clock.elapsedMilliseconds,
      'screenshot': shotPath,
      'probe': probe,
      'media': media,
      'sandboxReadyMs': sandboxReadyMs,
      'sandboxReady': sandboxReady,
    });
  }
}
