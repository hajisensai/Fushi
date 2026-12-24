import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/popup_header_buttons.dart'
    show kPopupTocSearchFeatureEnabled;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/pages/implementations/home_dictionary_page.dart';
import 'package:fushi/src/pages/implementations/home_page.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// 查词「目录 + 内容内搜索」真 app 实测（BUG-6414）：导入若干本 MDX → 查词 → 等目录空闲
/// 建完 → 目录菜单 → 搜索 → 下一处 → 关闭。耗时只打印（机器差异大），断言只看功能。
///
/// 要先把 `kPopupTocSearchFeatureEnabled` 打开再编；关着时直接失败，不假装通过。跑法：
///   dart tool/heavy.dart -- powershell -ExecutionPolicy Bypass -File \
///     tool/run_windows_itest.ps1 -RunId popup-toc \
///     -DartDefine FUSHI_TOC_MDX_DIRS=D:/dicts/A,D:/dicts/B \
///     integration_test/popup_toc_find_itest.dart
/// 可选 `FUSHI_TOC_LOOKUP_JSON`：一份导出的 `lookupEntries`，换进同一个弹窗再量一遍
/// （几十本词典的大结果，不必真的全部导入）。
const String _dirs = String.fromEnvironment('FUSHI_TOC_MDX_DIRS');
const String _bigJson = String.fromEnvironment('FUSHI_TOC_LOOKUP_JSON');
const String _word = String.fromEnvironment(
  'FUSHI_TOC_WORD',
  defaultValue: 'take',
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'popup contents + find in content on real MDX',
    skip: _dirs.isEmpty,
    timeout: const Timeout(Duration(minutes: 15)),
    (WidgetTester tester) async {
      expect(kPopupTocSearchFeatureEnabled, isTrue, reason: '先打开功能开关再编');
      await launchFushiTestApp();
      expect(await waitForHome(tester), isTrue);
      final AppModel appModel = await readyAppModel(tester);

      for (final String dir in _dirs.split(',')) {
        final ValueNotifier<String> progress = ValueNotifier<String>('');
        final ValueNotifier<int?> count = ValueNotifier<int?>(null);
        final ValueNotifier<int?> total = ValueNotifier<int?>(null);
        final Stopwatch clock = Stopwatch()..start();
        await appModel.dictionaryMaintenance.importDictionaryFromDirectory(
          directory: Directory(dir),
          progressNotifier: progress,
          countNotifier: count,
          totalNotifier: total,
          onImportSuccess: () {},
        );
        debugPrint('[popup-toc] import $dir ${clock.elapsedMilliseconds} ms');
      }

      HomePage.debugSelectTab!(HomeTab.dictionaries);
      for (
        int i = 0;
        i < 100 && find.byType(HomeDictionaryPage).evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final HomeDictionarySearchDebug page =
          tester.state(find.byType(HomeDictionaryPage))
              as HomeDictionarySearchDebug;
      await page.debugSearch(_word).timeout(const Duration(seconds: 60));
      final Finder view = find.byWidgetPredicate(
        (Widget w) =>
            w is DictionaryPopupWebView && w.result.searchTerm == _word,
      );
      for (int i = 0; i < 300 && view.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final DictionaryPopupWebViewState popup = tester.state(view.first);
      // 控制器 / 文档没就绪时 evaluateJavascript 直接丢掉脚本：等首个词条真的渲染出来。
      Object? ready;
      for (int i = 0; i < 300 && ready != true; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        ready = await popup.debugEval('!!document.querySelector(".entry")');
      }
      expect(ready, isTrue, reason: '查词结果 30 秒内没有渲染出词条');

      Future<Map<String, Object?>> probe(String name, String js) async {
        await popup.debugEval(
          'window.__p=null;(async function(){var nx=function(){return new '
          'Promise(function(r){requestAnimationFrame(r);});};$js})()'
          '.then(function(r){window.__p=JSON.stringify(r);},'
          'function(e){window.__p=JSON.stringify({error:String(e&&e.stack||e)});});"ok"',
        );
        Object? raw;
        for (int i = 0; i < 600 && raw is! String; i++) {
          await tester.pump(const Duration(milliseconds: 100));
          raw = await popup.debugEval('window.__p');
        }
        debugPrint('[popup-toc] $name $raw');
        final Map<String, Object?> data =
            jsonDecode(raw! as String) as Map<String, Object?>;
        expect(data['error'], isNull);
        return data;
      }

      Future<void> shot(String name) => captureWebViewWith(name, () async {
        final List<int>? png = await popup.debugCaptureWebView();
        return png == null ? null : Uint8List.fromList(png);
      });

      // [requireToc]：正文带脚本的 MDX 整条放在隔离 iframe 里，目录与搜索够不到，此时只
      // 报数不断言。
      Future<void> round(String tag, {required bool requireToc}) async {
        final Map<String, Object?> toc = await probe(
          '$tag toc',
          '''
          var t=performance.now();
          var left=function(){return __fushiTocDebug.blocks().filter(function(b){return !b.groupEl.__fushiToc;}).length;};
          while(performance.now()-t<40000&&(window._renderInProgress||!document.querySelector('.entry')||left()))await new Promise(function(r){setTimeout(r,50);});
          var b=__fushiTocDebug.blocks();
          return {ms:Math.round(performance.now()-t),enabled:window.__fushiTocFeatureEnabled,left:left(),blocks:b.length,
            nodes:b.reduce(function(n,x){return n+x.groupEl.__fushiToc.flat.length;},0),dom:document.querySelectorAll('*').length,sandboxed:b.filter(function(x){return !!x.bodyEl.querySelector('iframe.dict-script-sandbox');}).length};''',
        );
        expect(toc['enabled'], isTrue);
        expect(toc['left'], 0);
        if (!requireToc && toc['nodes'] == 0) return;
        expect(toc['nodes']! as num, greaterThan(0));
        await probe(
          '$tag menu',
          '''
          var t=performance.now();window.fushiPopupToggleToc();await nx();await nx();
          return {ms:Math.round(performance.now()-t),rows:document.querySelectorAll('.fushi-toc-row').length};''',
        );
        await tester.pump(const Duration(milliseconds: 400));
        await shot('$tag-menu');
        final Map<String, Object?> found = await probe(
          '$tag find',
          '''
          window.fushiPopupToggleToc();await nx();await nx();
          var o={},t=performance.now();window.fushiPopupOpenFind();await nx();await nx();o.openMs=Math.round(performance.now()-t);
          var f=__fushiTocDebug.find();
          for(var q of ['e','the']){t=performance.now();f.query=q;f.input.value=q;__fushiFindRun({fromStart:true});await nx();await nx();o[q]=[Math.round(performance.now()-t),f.hits.length];}
          t=performance.now();__fushiTocRouteAction('next');await nx();await nx();o.nextMs=Math.round(performance.now()-t);
          o.hits=f.hits.length;o.index=f.index;o.painted=(CSS.highlights.get('fushi-find')||{size:0}).size;return o;''',
        );
        expect(found['hits']! as num, greaterThan(0));
        expect(found['painted']! as num, greaterThan(0));
        await tester.pump(const Duration(milliseconds: 400));
        await shot('$tag-find');
        await probe(
          '$tag close',
          '''
          var t=performance.now();__fushiFindClose({keepPosition:true});await nx();await nx();
          return {ms:Math.round(performance.now()-t),bars:document.querySelectorAll('.fushi-find-bar').length};''',
        );
      }

      await round('real', requireToc: false);
      if (_bigJson.isNotEmpty) {
        final String entries = File(_bigJson).readAsStringSync();
        await popup.debugEval(
          'window.lookupEntries=$entries;window.renderPopup();"ok"',
        );
        await round('big', requireToc: true);
      }
    },
  );
}
