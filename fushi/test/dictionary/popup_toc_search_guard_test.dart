// 查词弹窗「目录 + 内容内搜索」。
//
// 两层：
//   ① 行为级——Node 真执行 popup.js（见同名 .js）：目录三种来源、黄点、搜索范围 / 计数 /
//      折叠 / Esc 清理、::highlight 与 <mark> 回退。无 node 时 skip。
//   ② 源码级——popup.js 用到的每条文案都由宿主注入（window.i18nToc<名字>），原句桥
//      lookupSentence 的 JS 门控、能力清单与各宿主声明对齐，顶栏按钮接到
//      同一个 JS 入口。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart';
import 'package:fushi/src/lookup/popup_bridge_manifest.dart';
import 'package:fushi/src/pages/implementations/dict_style_preview.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  test('popup toc / in-content search (executes popup.js via node)', () async {
    final String? nodeExe = _resolveNode();
    if (nodeExe == null) {
      markTestSkipped('node not found on PATH; skipping JS behavior execution');
      return;
    }
    const String jsTest = 'test/dictionary/popup_toc_search_test.js';
    expect(File(jsTest).existsSync(), isTrue);
    final ProcessResult result = await Process.run(nodeExe, <String>[
      jsTest,
    ], workingDirectory: Directory.current.path);
    expect(
      result.exitCode,
      0,
      reason:
          'popup toc/search JS behavior test failed.\n'
          'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
    );
    expect(result.stdout.toString(), contains('all assertions passed'));
  });

  group('popup toc / search wiring', () {
    final String js = File('assets/popup/popup.js').readAsStringSync();

    test('popup.js 用到的每条目录 / 搜索文案都由宿主注入', () {
      final Set<String> used = <String>{
        for (final RegExpMatch m in RegExp(
          r"__fushiTocText\('([A-Za-z]+)'",
        ).allMatches(js))
          m.group(1)!,
      };
      expect(used, isNotEmpty);
      // 注入表走语法树：popupTocI18nJs 里 `strings` 这张 Map 字面量的键（不拿正则抠源码原文）。
      final DartSource injectionSrc = DartSource.file(
        'lib/src/pages/implementations/popup_settings_injection.dart',
      );
      final AstNode injectFn = injectionSrc.declaration('popupTocI18nJs');
      final Expression table = variableInitializerIn(injectFn, 'strings');
      expect(table, isA<SetOrMapLiteral>());
      final Set<String> injected = <String>{
        for (final CollectionElement e in (table as SetOrMapLiteral).elements)
          if (e is MapLiteralEntry) stringValue(e.key),
      };
      expect(injected, used);
      final String injection = injectionSrc.code(injectFn);
      expect(injection, contains(r'window.i18nToc$name = '));
      expect(js, contains("window['i18nToc' + name]"));
    });

    test('原句桥 lookupSentence：JS 门控 / 能力清单 / 各宿主声明对齐', () {
      // JS 经能力闸门发起，且仍要宿主注入的「接得出当前句」门控。
      expect(js, contains('window.__fushiLookupSentenceHost === true'));
      expect(js, contains("fushiHasBridge('lookupSentence')"));
      expect(js, contains("__fushiPopupBridge.callHandler('lookupSentence')"));
      expect(
        PopupBridge.fromWire('lookupSentence'),
        PopupBridge.lookupSentence,
      );
      // 只在 app 内：扩展不代答，应用外宿主、预览声明 false。
      expect(PopupBridge.lookupSentence.extension, PopupExtensionRoute.none);
      expect(
        const OverlayPopupBridgeHost(
          advancedMiningHandoff: true,
          sourceStrip: true,
          crossAppAudio: true,
        ).supports(PopupBridge.lookupSentence),
        isFalse,
      );
      expect(
        const DictStylePreviewBridgeHost().supports(PopupBridge.lookupSentence),
        isFalse,
      );
      final String webview = File(
        'lib/src/pages/implementations/dictionary_popup_webview.dart',
      ).readAsStringSync();
      expect(webview, contains('PopupBridge.lookupSentence => (args) async {'));
      expect(
        webview,
        contains('window.__fushiLookupSentenceHost = \$copySentenceHost;'),
      );
    });

    test('弹窗顶栏目录按钮与 T 键走同一个 JS 入口', () {
      expect(js, contains('window.fushiPopupToggleToc = function'));
      final String webview = File(
        'lib/src/pages/implementations/dictionary_popup_webview.dart',
      ).readAsStringSync();
      expect(
        webview,
        contains('window.fushiPopupToggleToc && window.fushiPopupToggleToc();'),
      );
      final String layer = File(
        'lib/src/pages/implementations/dictionary_popup_layer.dart',
      ).readAsStringSync();
      expect(
        RegExp('toggleTableOfContents\\(\\)').allMatches(layer).length,
        2,
        reason: '平铺按钮与紧凑档「⋯」菜单项各一处',
      );
    });

    test('目录挂钩在渲染管线上：重渲染清状态、渲染完空闲构建、词条带下标', () {
      expect(js, contains('__fushiTocReset();'));
      expect(
        js,
        contains(
          "if (!stillRendering && typeof __fushiTocSchedule === 'function') "
          '__fushiTocSchedule();',
        ),
      );
      expect(js, contains('entryDiv.dataset.fushiEntryIdx = String(idx);'));
      expect(js, contains('dictWrapper.__fushiTocItems = contents;'));
    });

    test('BUG-6244：多列 masonry 下不对 .dict-label 无条件设 position: sticky', () {
      final String css = File('assets/popup/popup.css').readAsStringSync();
      expect(
        css,
        isNot(
          contains(
            '\n.glossary-section > .category-body > .glossary-group > .dict-label {\n'
            '    position: sticky;',
          ),
        ),
        reason:
            '多列 masonry 下 <details> 为 position:absolute，对 <summary.dict-label> 设 '
            'position:sticky 会触发 Chromium 滚动错位遮挡正文',
      );
      expect(
        css,
        contains(
          'html.fushi-toc-enabled .glossary-section > .category-body:not([data-masonry-cols]) > .glossary-group > .dict-label',
        ),
      );
      expect(
        css,
        contains(
          'html.fushi-toc-enabled .glossary-section > .category-body[data-masonry-cols="1"] > .glossary-group > .dict-label',
        ),
      );
      expect(
        css,
        isNot(contains('\n.glossary-group > :not(summary) {')),
        reason: '目录/搜索关闭时不对词典正文挂 opacity transition',
      );
      expect(
        css,
        contains('html.fushi-toc-enabled .glossary-group > :not(summary)'),
      );
    });
  });
}

String? _resolveNode() {
  final List<String> candidates = Platform.isWindows
      ? <String>['node.exe', 'node']
      : <String>['node'];
  for (final String name in candidates) {
    try {
      final ProcessResult probe = Process.runSync(name, <String>['--version']);
      if (probe.exitCode == 0) return name;
    } on ProcessException {
      // try next candidate
    }
  }
  return null;
}
