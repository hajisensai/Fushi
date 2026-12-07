// 导入牌组卡面探针（Windows 离屏 runner，手动跑；BUG-5949 / BUG-5950）：可选先播种一份已有库，
// 把已有牌组逐个打开（证明旧卡照常渲染），再走 app 的导入入口导入给定的 .apkg，打开导入出的每个
// 顶层牌组，问题面 / 答案面各记一次卡面 DOM 状态（脚本是否跑完、回退文字是否隐藏、图片是否都加载、
// 媒体请求命中与否、页内锚点是否同文档跳转）并截图。
//
//   .\tool\run_windows_itest.ps1 integration_test/srs_apkg_card_media_itest.dart `
//     -DartDefine @('FUSHI_PROBE_APKG=C:/decks', 'FUSHI_PROBE_SRS_SEED=C:/seed-dir')
//
// - FUSHI_PROBE_APKG：放 .apkg 的目录（按文件名顺序导入）或分号分隔的包路径（必填）。
// - FUSHI_PROBE_SRS_SEED：可选，含 fushi.db（连 -wal / -shm）、srs.db 与 srs_media/ 的目录；只读拷进隔离根。
// 证据：每面一行 `[srs-media] …` + `srs-media-<n>-<deck>-<side>.png`，同时写进隔离根的 srs_media_probe.txt。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/srs/srs_card_face.dart';
import 'package:fushi/src/pages/implementations/srs/srs_review_page.dart';
import 'package:fushi/src/srs/srs_import_entry.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/startup/test_environment.dart';
import 'package:fushi_engine/srs/apkg/srs_import_report.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

const String _apkgs = String.fromEnvironment('FUSHI_PROBE_APKG');

/// 单次卡面取证的上限：WebView 卡住时记一行 TimeoutException 继续，不把整个探针挂死。
const Duration _evalTimeout = Duration(seconds: 15);
const String _seed = String.fromEnvironment('FUSHI_PROBE_SRS_SEED');

/// 卡面状态：通用字段（任何牌组都能看）+ 合成陷阱牌组的专用标记（`__trap` / `#fallback` / `#target`）。
const String _stateScript = '''
(function(){
  var qa = document.getElementById('qa') || document.getElementById('fushi-card-root') || document.body;
  var imgs = [].slice.call(document.images).map(function(i){
    return { s: (i.getAttribute('src') || '').slice(-48), c: i.complete, w: i.naturalWidth };
  });
  function vis(id){
    var e = document.getElementById(id);
    if (!e) return null;
    var cs = getComputedStyle(e);
    return cs.display + '/' + cs.visibility;
  }
  // 卡面用到的 @font-face：error = 字体文件没取到。
  var faces = [];
  if (document.fonts) document.fonts.forEach(function(f){ faces.push(f); });
  return JSON.stringify({
    fonts: faces.filter(function(f){ return f.status === 'loaded'; }).length + '/' + faces.length,
    fontErrors: faces.filter(function(f){ return f.status === 'error'; })
      .map(function(f){ return f.family.replace(/["']/g, ''); }).slice(0, 6),
    trap: window.__trap || null,
    fallback: vis('fallback'),
    text: (qa.innerText || '').replace(/\\s+/g, ' ').trim().slice(0, 160),
    nimg: imgs.length,
    loaded: imgs.filter(function(i){ return i.c && i.w > 0; }).length,
    broken: imgs.filter(function(i){ return i.c && i.w === 0; }).map(function(i){ return i.s; }),
    base: document.baseURI.slice(0, 40),
    url: location.href.slice(0, 40),
  });
})()
''';

/// 点合成牌组的 `#jump`（`href="#target"`），看是否同文档跳转（hash 变、页面没换、滚到了目标）；
/// 再用脚本 `location.href = '#…'`（不经点击）跳一次：同文档跳转会同步改掉 hash，跨文档导航
/// 不会（任何牌组都测这一项）。
const String _anchorScript = '''
(function(){
  var before = location.href;
  var a = document.getElementById('jump');
  if (a) a.click();
  var t = document.getElementById('target');
  var clicked = location.hash;
  location.href = '#fushi-probe-js';
  var scripted = location.hash === '#fushi-probe-js' &&
      location.href.split('#')[0] === before.split('#')[0];
  var out = JSON.stringify({
    anchor: a ? clicked : null,
    sameDoc: location.href.split('#')[0] === before.split('#')[0],
    scriptedHash: scripted,
    cardStillThere: !!document.getElementById('qa'),
    targetTop: t ? Math.round(t.getBoundingClientRect().top) : null,
  });
  try { history.replaceState(null, '', before); } catch (e) {}
  window.scrollTo(0, 0);
  return out;
})()
''';

/// 卡面加固（BUG-5953 / 5627 / 5628）在真 WebView 里的表现：用户激活判据与 `window.open` 是否
/// 装上且改不动、`window.open` 不导航；卡面第一张图按 `Range: bytes=0-3` 取回是否是 206、4 字节，
/// 不带 Range 时是否 200 整份。取回是异步的，先发起、结果写进 `window.__probeHardening`，
/// [_hardeningReadScript] 稍后读。
const String _hardeningStartScript = '''
(function(){
  var out = { activation: typeof window.__fushiSrsUserActivated };
  var d = Object.getOwnPropertyDescriptor(window, '__fushiSrsUserActivated');
  out.activationLocked = !!d && d.writable === false && d.configurable === false;
  var before = location.href;
  try { out.openReturns = String(window.open('https://example.invalid/')); } catch (e) { out.openReturns = 'throw ' + e; }
  out.openNavigated = location.href !== before;
  var o = Object.getOwnPropertyDescriptor(window, 'open');
  out.openLocked = !!o && o.writable === false;
  out.capabilityArmed = window.__fushiSrsCapabilityArmed === true;
  var g = Object.getOwnPropertyDescriptor(window, '__fushiSrsGated');
  out.gateLocked = !!g && g.writable === false && g.configurable === false;
  try {
    out.gatedWithoutGesture = window.__fushiSrsGated('onSrsCardLink', {kind: 'external', href: 'https://example.invalid/'});
  } catch (e) { out.gatedWithoutGesture = 'throw ' + e; }
  var secret = '__SECRET__';
  out.secretKnown = secret.length === 32;
  out.secretInDom = document.documentElement.outerHTML.indexOf(secret) >= 0;
  fetch(location.href).then(function(r){ return r.text(); })
    .then(function(t){ out.secretInShellFetch = t.indexOf(secret) >= 0; },
      function(e){ out.secretInShellFetch = 'fetch error ' + e; });
  out.swRegister = 'none';
  if (navigator.serviceWorker && navigator.serviceWorker.register) {
    navigator.serviceWorker.register('sw.js').then(function(){ out.swRegister = 'registered'; },
      function(e){ out.swRegister = 'rejected'; });
  }
  // BUG-5964：页面自己的 <audio> 指向卡面媒体也能出时长、能拖（Linux 上 WPE 的媒体管线不认自定义
  // scheme）。`[sound:]` 按钮的 data-sound 是真实媒体名（含 shadow root 里的）。
  var sb = document.querySelector('[data-sound]');
  if (!sb) {
    document.querySelectorAll('*').forEach(function(el){
      if (!sb && el.shadowRoot) sb = el.shadowRoot.querySelector('[data-sound]');
    });
  }
  out.pageAudio = sb ? 'pending' : 'none';
  if (sb) {
    var pa = new Audio(); pa.muted = true; pa.preload = 'auto';
    pa.onloadedmetadata = function(){
      out.pageAudio = 'ok'; out.pageAudioDuration = pa.duration;
      try { pa.currentTime = pa.duration / 2; } catch (e) { out.pageAudioSeek = 'throw ' + e; }
    };
    pa.onseeked = function(){ out.pageAudioSeek = pa.currentTime > 0 ? 'ok' : 'zero'; };
    pa.onerror = function(){ out.pageAudio = 'error ' + (pa.error ? pa.error.code : '?'); };
    pa.src = new URL(encodeURIComponent(sb.getAttribute('data-sound')), location.href).href;
  }
  var img = document.images[0];
  window.__probeHardening = out;
  if (!img) { out.range = 'no image'; return JSON.stringify(out); }
  var src = img.currentSrc || img.src;
  out.src = src.slice(-40);
  fetch(src, { headers: { Range: 'bytes=0-3' } }).then(function(r){
    out.rangeStatus = r.status;
    return r.arrayBuffer();
  }).then(function(b){ out.rangeBytes = b.byteLength; })
    .catch(function(e){ out.rangeError = String(e); });
  fetch(src).then(function(r){
    out.wholeStatus = r.status;
    return r.arrayBuffer();
  }).then(function(b){ out.wholeBytes = b.byteLength; })
    .catch(function(e){ out.wholeError = String(e); });
  return JSON.stringify(out);
})()
''';

const String _hardeningReadScript =
    'JSON.stringify(window.__probeHardening || null)';

/// 外壳就在卡面媒体根上（`fushi-srs://srs.local/media/` / `https://srs.local/media/`）之后各端要一样的
/// 几件事（问题面跑一次，callAsyncJavaScript 的函数体）：
/// - 片段引用仍指本文档：SVG `<use href="#…">`、`fill="url(#…)"`、CSS `clip-path:url(#…)`；
/// - `<style>` 里的相对 `url()` 解析到媒体根；
/// - 卡片脚本 `fetch('<相对名>')` 拿到卡面媒体的字节（Anki 卡片常这样读 `_x.json`）；
/// - 文档源与 `localStorage`（卡片脚本常拿它记状态）。
/// 叠层留在页面上，由调用方截图后移除（`#__probe` 左起：蓝方块 = use，绿 = 渐变填充，品红被剪没 = clip-path）。
const String _baseScript = r'''
var out = {};
var host = document.createElement('div');
host.id = '__probe';
host.style.cssText = 'position:fixed;left:0;top:0;z-index:2147483647;background:#fff;';
host.innerHTML = '<svg width="200" height="60" xmlns="http://www.w3.org/2000/svg">' +
  '<defs><linearGradient id="__pg"><stop offset="0" stop-color="#00c000"/>' +
  '<stop offset="1" stop-color="#00c000"/></linearGradient>' +
  '<rect id="__pr" width="60" height="60" fill="#0000ff"/>' +
  '<clipPath id="__pc"><rect width="10" height="10"/></clipPath></defs>' +
  '<use id="__pu" href="#__pr"/>' +
  '<rect id="__pf" x="70" width="60" height="60" fill="url(#__pg)"/>' +
  '<rect id="__pk" x="140" width="60" height="60" fill="#ff00ff" style="clip-path:url(#__pc)"/>' +
  '</svg><div id="__pb"></div>';
var st = document.createElement('style');
st.textContent = '#__pb{background-image:url(_probe_rel.png)}';
host.appendChild(st);
document.body.appendChild(host);
var r = host.getBoundingClientRect();
out.useW = Math.round(document.getElementById('__pu').getBBox().width);
out.fillCss = getComputedStyle(document.getElementById('__pf')).fill;
var hitF = document.elementFromPoint(r.left + 100, r.top + 30);
out.fillHit = !!(hitF && hitF.id === '__pf');
var hitK = document.elementFromPoint(r.left + 170, r.top + 30);
out.clipOk = !(hitK && hitK.id === '__pk');
out.cssUrl = getComputedStyle(document.getElementById('__pb')).backgroundImage.slice(0, 60);
out.origin = location.origin;
try {
  localStorage.setItem('__probe', '1');
  out.storage = localStorage.getItem('__probe') === '1' ? 'ok' : 'lost';
  localStorage.removeItem('__probe');
} catch (e) {
  out.storage = 'error ' + e;
}
var img = [].slice.call(document.images).filter(function(i){ return i.naturalWidth > 0; })[0];
if (img) {
  var name = decodeURIComponent(new URL(img.src).pathname.split('/').pop());
  out.fetchName = name.slice(-32);
  try {
    var res = await fetch(name);
    out.fetch = res.status + ' ' + (await res.arrayBuffer()).byteLength;
  } catch (e) {
    out.fetch = 'error ' + e;
  }
}
return JSON.stringify(out);
''';

void _copyTree(Directory from, Directory to) {
  to.createSync(recursive: true);
  for (final FileSystemEntity e in from.listSync(recursive: true)) {
    final String rel = p.relative(e.path, from: from.path);
    if (e is Directory) {
      Directory(p.join(to.path, rel)).createSync(recursive: true);
    } else if (e is File) {
      e.copySync(p.join(to.path, rel));
    }
  }
}

/// 探针行同时写进隔离根里的文件：runner 卡住被杀时 stdout 会丢。
void _log(String line) {
  debugPrint(line);
  final Directory? docs = fushiTestDirectory('app-documents');
  if (docs == null) return;
  File(
    p.join(docs.path, 'srs_media_probe.txt'),
  ).writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
}

/// [_apkgs] 是目录时取其中全部 .apkg（按文件名排序），否则按分号拆成路径。
/// 目录形式给 runner 用：它经 cmd.exe 转发参数，值里的分号会被拆开。
List<String> _packagePaths() {
  final Directory dir = Directory(_apkgs);
  if (dir.existsSync()) {
    return dir
        .listSync()
        .whereType<File>()
        .map((File f) => f.path)
        .where((String path) => path.toLowerCase().endsWith('.apkg'))
        .toList()
      ..sort();
  }
  return _apkgs.split(';').where((String s) => s.isNotEmpty).toList();
}

String _slug(String s) =>
    s.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_').replaceAll(RegExp(r'_+$'), '');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('导入牌组：已有卡照常、导入卡的脚本 / 运行时媒体 / 锚点都可用', (WidgetTester tester) async {
    if (_seed.isNotEmpty) {
      final Directory support = fushiTestDirectory('app-support')!;
      for (final String name in <String>[
        'fushi.db',
        'fushi.db-wal',
        'fushi.db-shm',
        'srs.db',
        'srs.db-wal',
        'srs.db-shm',
      ]) {
        final File f = File(p.join(_seed, name));
        if (f.existsSync()) f.copySync(p.join(support.path, name));
      }
      final Directory media = Directory(p.join(_seed, 'srs_media'));
      if (media.existsSync()) {
        _copyTree(media, Directory(p.join(support.path, 'srs_media')));
      }
    }

    await launchFushiTestApp();
    expect(await waitForHome(tester), isTrue, reason: '主页应在 90s 内出现');
    final AppModel appModel = await readyAppModel(tester);
    await appModel.setModuleEnabled(ModuleId.srs, true);
    await tester.pump(const Duration(seconds: 1));
    final ProviderContainer container = ProviderScope.containerOf(
      appModel.navigatorKey.currentContext!,
    );
    final SrsDbStore store = (await container.read(srsStoreProvider.future))!;
    final SrsMediaStore media = (await container.read(
      srsMediaStoreProvider.future,
    ))!;

    int shotNo = 0;

    /// 打开一个牌组的复习页，问题面 / 答案面各记一次状态并截图；返回问题面状态（没出卡面 = ''）。
    // 脚本 `location.href = '#…'` 没成同文档跳转（把外壳导航走了）的卡面。
    final List<String> scriptedHashLost = <String>[];
    final List<String> pageAudioFailed = <String>[];

    Future<String> openDeck(String deckId, String label) async {
      final String tag = '${++shotNo}-${_slug(label)}';
      SrsWebCardFace.debugController = null;
      int served = 0;
      final List<String> misses = <String>[];
      SrsWebCardFace.debugMediaServed = (Uri url, int bytes, int ms) {
        final String name = url.pathSegments.isEmpty
            ? '$url'
            : url.pathSegments.last;
        if (bytes > 0) {
          served++;
        } else {
          misses.add(name);
        }
      };
      unawaited(
        appModel.navigatorKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (BuildContext _) =>
                SrsReviewPage(deckId: deckId, deckName: label),
          ),
        ),
      );
      final Stopwatch clock = Stopwatch()..start();
      InAppWebViewController? controller;
      String state = '';
      while (clock.elapsed < const Duration(seconds: 60)) {
        await tester.pump(const Duration(milliseconds: 100));
        controller ??= SrsWebCardFace.debugController;
        if (controller == null) continue;
        try {
          state =
              '${await controller.evaluateJavascript(source: _stateScript).timeout(const Duration(seconds: 2))}';
        } catch (_) {
          continue;
        }
        if (state.contains('"text":"') && !state.contains('"text":""')) break;
      }

      Future<void> settle() async {
        // 留 4 s 让卡片脚本把运行时媒体请求发完。
        final Stopwatch tail = Stopwatch()..start();
        while (tail.elapsed < const Duration(seconds: 4)) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      Future<String> capture(String side) async {
        await settle();
        String s = '';
        String anchor = '';
        try {
          s = '${await controller?.evaluateJavascript(source: _stateScript).timeout(_evalTimeout)}';
        } catch (e) {
          s = 'eval error: $e';
        }
        // 先截图（卡面原样），再点页内锚点（会滚动）。
        final Uint8List? png = await controller?.takeScreenshot().timeout(
          _evalTimeout,
          onTimeout: () => null,
        );
        if (png != null) {
          final String path =
              '${observeScreenshotDir().path}/srs-media-$tag-$side.png';
          await File(path).writeAsBytes(png, flush: true);
        }
        try {
          anchor =
              '${await controller?.evaluateJavascript(source: _anchorScript).timeout(_evalTimeout)}';
        } catch (e) {
          anchor = 'eval error: $e';
        }
        Object? parsed;
        try {
          parsed = jsonDecode(anchor);
        } on FormatException {
          parsed = null;
        }
        if (parsed is! Map || parsed['scriptedHash'] != true) {
          scriptedHashLost.add('$tag $side');
        }
        // 媒体计数在叠层探针之前取：探针自己的 fetch 不算卡片的请求。
        final String mediaCounts = 'served=$served misses=$misses';
        String hardening = '';
        try {
          await controller?.evaluateJavascript(
            source: _hardeningStartScript.replaceAll(
              '__SECRET__',
              SrsWebCardFace.debugCapabilitySecret ?? '',
            ),
          );
          final Stopwatch wait = Stopwatch()..start();
          while (wait.elapsed < const Duration(seconds: 3)) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          hardening =
              '${await controller?.evaluateJavascript(source: _hardeningReadScript)}';
        } catch (e) {
          hardening = 'eval error: $e';
        }
        Object? hard;
        try {
          hard = jsonDecode(hardening);
        } on FormatException {
          hard = null;
        }
        final Object? pageAudio = hard is Map ? hard['pageAudio'] : null;
        if (pageAudio != 'ok' && pageAudio != 'none') {
          pageAudioFailed.add('$tag $side: $pageAudio');
        }
        String based = '';
        final InAppWebViewController? web = controller;
        if (side == 'front' && web != null) {
          try {
            final CallAsyncJavaScriptResult? r = await web
                .callAsyncJavaScript(functionBody: _baseScript)
                .timeout(const Duration(seconds: 10));
            based = '${r?.error ?? r?.value}';
            final Uint8List? shot = await web.takeScreenshot();
            if (shot != null) {
              await File(
                '${observeScreenshotDir().path}/srs-media-$tag-base.png',
              ).writeAsBytes(shot, flush: true);
            }
          } catch (e) {
            based = 'eval error: $e';
          }
          try {
            await web.evaluateJavascript(
              source:
                  "var p=document.getElementById('__probe');if(p)p.remove();",
            );
          } catch (_) {}
        }
        _log(
          '[srs-media] $tag $side state=$s anchor=$anchor '
          'hardening=$hardening ${based.isEmpty ? '' : 'base=$based '}$mediaCounts',
        );
        return s;
      }

      final String front = controller == null ? '' : await capture('front');
      if (controller != null) {
        // 显示答案：复习页的主操作键（Enter），焦点驱动，不点坐标。
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await capture('back');
      } else {
        _log('[srs-media] $tag no card face within 60 s');
      }
      SrsWebCardFace.debugMediaServed = null;
      appModel.navigatorKey.currentState!.pop();
      for (int i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      return front;
    }

    Future<List<SrsDeckSummary>> openable() async =>
        (await store.deckSummaries())
            .where((SrsDeckSummary d) => d.depth == 0 && d.totalCards > 0)
            .toList();

    // 1. 已有牌组（播种的库；旧版本导入的卡没有媒体别名）。
    final List<SrsDeckSummary> existing = await openable();
    final Set<String> existingIds = <String>{
      for (final SrsDeckSummary d in existing) d.deck.id,
    };
    _log('[srs-media] existing decks: ${existing.length}');
    int existingRendered = 0;
    for (final SrsDeckSummary d in existing) {
      if ((await openDeck(d.deck.id, 'existing ${d.fullName}')).isNotEmpty) {
        existingRendered++;
      }
    }

    // 2. 导入。
    for (final String path in _packagePaths()) {
      final Stopwatch clock = Stopwatch()..start();
      final SrsImportReport report = await runSrsAnkiImport(
        store: store,
        media: media,
        file: File(path),
      );
      _log(
        '[srs-media] imported ${p.basename(path)} in ${clock.elapsedMilliseconds} ms: '
        'notes+${report.notesAdded} cards+${report.cardsAdded} '
        'media=${report.mediaStored} missing=${report.mediaMissing.length}',
      );
    }
    container.invalidate(srsRevisionProvider);
    await tester.pump(const Duration(seconds: 1));

    // 3. 导入出的牌组。
    final List<SrsDeckSummary> imported = (await openable())
        .where((SrsDeckSummary d) => !existingIds.contains(d.deck.id))
        .toList();
    _log('[srs-media] imported decks: ${imported.length}');
    int importedRendered = 0;
    for (final SrsDeckSummary d in imported) {
      if ((await openDeck(d.deck.id, d.fullName)).isNotEmpty) {
        importedRendered++;
      }
    }
    _log(
      '[srs-media] rendered existing=$existingRendered/${existing.length} '
      'imported=$importedRendered/${imported.length}',
    );
    expect(existingRendered, existing.length, reason: '已有牌组都应出卡面');
    expect(imported, isNotEmpty, reason: '导入应建出至少一个牌组');
    expect(importedRendered, imported.length, reason: '导入的牌组都应出卡面');
    expect(
      scriptedHashLost,
      isEmpty,
      reason: "脚本 location.href = '#x' 应是同文档跳转（外壳挂在媒体前缀上）",
    );
    expect(
      pageAudioFailed,
      isEmpty,
      reason: '页面自己的 <audio> 指向卡面媒体应能出时长（BUG-5964）',
    );
  }, skip: _apkgs.isEmpty);
}
