// BUG-2041：词形变化语法说明只能有**一套**呈现。
//
// 用户原话：「到底用不用点击，点击和不点击的统一改一下吧」。此前同一段
// data-description 披两套皮——click 走 popup.html 的静态 `.overlay` 全屏卡片
// （showDescription / closeOverlay），hover 走 `.grammar-tooltip` 浮层，两套 DOM、
// 两套定位、两套关闭、两套配色字号；`.overlay` 还是顶层节点、不在 .entry 内，点它
// 正文会落到 document dismiss 分支把整个查词窗关掉。
//
// 分工（别把这条守卫当成行为测试）：
//  · 交互语义（hover 预览 / click 钉住 / toggle / 点别处收起 / zoom 折算）由
//    `tools/browser-extension/grammar-tooltip-single-surface.test.js` 真执行 popup.js
//    切片来验——那才是能抓住逻辑退化的层。
//  · 这条守卫只钉「旧那套没有复活、三镜像没漏同步」，是行为测试覆盖不到的结构面。
//
// 注意：popup.js / popup.css 的**注释里**会长期出现 `.overlay`、`showDescription`
// 这些词（讲的正是这段历史），所以判据必须遮掉注释再看，否则这条守卫永远红。
// 遮罩一律走 test/helpers/source_guard.dart 的 maskJsComments / maskCssComments：
// 手写的「找 // 和 /*」会把字符串和正则里的斜杠当成注释起点，一路吃掉真代码——
// 本守卫第一版正是这么把 dismiss 豁免那行吃没了、自己红的（也正是
// test/tools/source_guard_adoption_test.dart 明令禁止手写剥离的原因）。
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show
        AdjacentStrings,
        CompilationUnit,
        InterpolationElement,
        InterpolationString,
        SimpleStringLiteral,
        StringInterpolation,
        StringLiteral;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';

bool _isWordChar(int u) =>
    (u >= 0x61 && u <= 0x7A) ||
    (u >= 0x41 && u <= 0x5A) ||
    (u >= 0x30 && u <= 0x39) ||
    u == 0x5F;

bool _isLowerAscii(int u) => u >= 0x61 && u <= 0x7A;

bool _isJsIdentStart(int u) =>
    (u >= 0x61 && u <= 0x7A) ||
    (u >= 0x41 && u <= 0x5A) ||
    u == 0x5F ||
    u == 0x24;

bool _isJsIdentChar(int u) => _isJsIdentStart(u) || (u >= 0x30 && u <= 0x39);

/// 从 Dart AST 收集所有字符串字面量的静态文本（跳过注释，拼接相邻字符串）。
List<String> _dartStringContents(CompilationUnit unit) {
  final List<String> out = <String>[];
  for (final StringLiteral s in nodesOf<StringLiteral>(unit)) {
    if (s.parent is AdjacentStrings) continue;
    final StringBuffer buf = StringBuffer();
    void append(StringLiteral lit) {
      switch (lit) {
        case SimpleStringLiteral():
          buf.write(lit.value);
        case AdjacentStrings():
          for (final StringLiteral part in lit.strings) {
            append(part);
          }
        case StringInterpolation():
          for (final InterpolationElement el in lit.elements) {
            if (el is InterpolationString) {
              buf.write(el.value);
            } else {
              buf.write(' ');
            }
          }
      }
    }

    append(s);
    out.add(buf.toString());
  }
  return out;
}

/// 从内联 HTML 文本提取 `on[a-z]+="fn(` 中的处理函数名。
Iterable<String> _inlineEventHandlers(String text) sync* {
  final int n = text.length;
  int i = 0;
  while (i < n) {
    if (text.codeUnitAt(i) != 0x6F ||
        i + 1 >= n ||
        text.codeUnitAt(i + 1) != 0x6E) {
      i++;
      continue;
    }
    if (i > 0 && _isWordChar(text.codeUnitAt(i - 1))) {
      i++;
      continue;
    }
    int j = i + 2;
    while (j < n && _isLowerAscii(text.codeUnitAt(j))) {
      j++;
    }
    if (j == i + 2 ||
        j + 1 >= n ||
        text.codeUnitAt(j) != 0x3D ||
        text.codeUnitAt(j + 1) != 0x22) {
      i++;
      continue;
    }
    final int fnStart = j + 2;
    if (fnStart >= n || !_isJsIdentStart(text.codeUnitAt(fnStart))) {
      i++;
      continue;
    }
    int fnEnd = fnStart + 1;
    while (fnEnd < n && _isJsIdentChar(text.codeUnitAt(fnEnd))) {
      fnEnd++;
    }
    if (fnEnd < n && text.codeUnitAt(fnEnd) == 0x28) {
      yield text.substring(fnStart, fnEnd);
      i = fnEnd + 1;
    } else {
      i++;
    }
  }
}

void main() {
  const List<String> roots = <String>[
    'assets/popup',
    'assets/browser_extension/vendor',
    '../tools/browser-extension/vendor',
  ];

  String read(String root, String name) =>
      File('$root/$name').readAsStringSync();

  group('语法说明只有一套呈现（BUG-2041）', () {
    for (final String root in roots) {
      test('[$root] 旧的 .overlay 全屏卡片没有复活', () {
        final String html = read(root, 'popup.html');
        expect(
          html.contains('class="overlay"'),
          isFalse,
          reason:
              '$root/popup.html 又出现了 `.overlay` 静态节点——'
              '它是顶层元素、不在 .entry 内，点它正文会落到 document dismiss 分支'
              '把整个查词窗关掉，而且和 .grammar-tooltip 是同一段文字的两套皮',
        );
        expect(html.contains('overlay-content'), isFalse);
        expect(html.contains('overlay-title'), isFalse);

        final String js = maskJsComments(read(root, 'popup.js'));
        for (final String dead in <String>[
          'function showDescription',
          'function closeOverlay',
        ]) {
          expect(
            js.contains(dead),
            isFalse,
            reason: '$root/popup.js 又长出了 $dead（第二套呈现）',
          );
        }

        final String css = maskCssComments(read(root, 'popup.css'));
        for (final String dead in <String>[
          '.overlay-title',
          '.overlay-content',
          '.overlay-close',
        ]) {
          expect(
            css.contains(dead),
            isFalse,
            reason: '$root/popup.css 又长出了 $dead 的样式',
          );
        }
      });

      test('[$root] 唯一那套浮层的两态样式齐全', () {
        final String css = read(root, 'popup.css');
        for (final String needed in <String>[
          '.grammar-tooltip {',
          '.grammar-tooltip.is-pinned {',
          '.grammar-tooltip-body {',
          '.grammar-tooltip.is-pinned .grammar-tooltip-title {',
          '.grammar-tooltip.is-pinned .grammar-tooltip-close {',
        ]) {
          expect(
            css.contains(needed),
            isTrue,
            reason:
                '$root/popup.css 缺少浮层规则 `$needed`——'
                '钉住态少了它就退回预览态观感（不可交互 / 没有标题和关闭按钮）',
          );
        }
      });
    }

    // 弹窗 HTML 除了三份 popup.html，还有一份**内联拼装**的副本（桌面 about:blank；
    // Android 原生弹窗 Activity 那份已随该 Activity 删除）。BUG-2041 删 `.overlay` 时漏了
    // 内联副本：那个「×」
    // 成了弹窗底部的一行裸文字，一点就 `ReferenceError: closeOverlay is not defined`
    // （用户本机错误日志 2026-10-13）。
    const List<String> inlineHtmlSources = <String>[
      'lib/src/pages/implementations/dictionary_popup_webview.dart',
    ];
    for (final String path in inlineHtmlSources) {
      test('[$path] 内联弹窗 HTML 没有旧 .overlay 节点', () {
        final String source = File(path).readAsStringSync();
        for (final String dead in <String>[
          'class="overlay"',
          'overlay-close',
          'overlay-content',
          'closeOverlay(',
        ]) {
          expect(
            source.contains(dead),
            isFalse,
            reason: '$path 的内联弹窗 HTML 还留着 `$dead`（popup.html 早已删掉）',
          );
        }
      });

      test('[$path] 内联 HTML 的 on* 处理函数都在 popup.js 里定义', () {
        final DartSource source = DartSource.file(path);
        final String js = maskJsComments(read('assets/popup', 'popup.js'));
        final List<String> handlers = <String>[
          for (final String text in _dartStringContents(source.unit))
            ..._inlineEventHandlers(text),
        ];
        for (final String name in handlers) {
          expect(
            RegExp('function\\s+${RegExp.escape(name)}\\s*\\(').hasMatch(js) ||
                RegExp(
                  '(?:window\\.|\\b)${RegExp.escape(name)}\\s*=',
                ).hasMatch(js),
            isTrue,
            reason: '$path 的内联 HTML 调用了 $name()，popup.js 里没有它',
          );
        }
      });
    }

    test('判据本身：认得出字符串里的 on* 处理函数，注释与非调用不算', () {
      final DartSource sample = DartSource(r'''
// '<a onclick="commented()">'
final String a = '<div onclick="closeOverlay()">'
    '<img src="$x" onerror="onImg(this)">';
final String b = '<meta content="x()"><a onclick="1 + f()" data-xon="g()">';
''');
      expect(
        <String>[
          for (final String text in _dartStringContents(sample.unit))
            ..._inlineEventHandlers(text),
        ],
        <String>['closeOverlay', 'onImg'],
      );
    });

    test('钉住态在 document dismiss 分支里被豁免（否则点说明就关窗）', () {
      final String js = maskJsComments(read('assets/popup', 'popup.js'));
      expect(
        js.contains(".closest('.grammar-tooltip')"),
        isTrue,
        reason:
            '钉住态是可交互的、且挂在 __fushiOverlayParent() 顶层不在 .entry 内。'
            'popup.js 末尾的 document click dismiss 必须显式豁免它，'
            '否则点说明正文会一路落到 tapOutside 把整个查词窗关掉（旧 .overlay 的老毛病）',
      );
    });

    test('浮层不再依赖 .overlay 承担窄屏，改由 JS 现算 max-width', () {
      final String js = maskJsComments(read('assets/popup', 'popup.js'));
      expect(
        js.contains('style.maxWidth'),
        isTrue,
        reason:
            '原 `.overlay` 存在的唯一理由是「窄屏放不下浮层」。删掉它之后，'
            '窄屏自适应必须由 showGrammarTooltip 按视口现算 max-width 承担，'
            '否则窄屏上浮层会顶出视口',
      );
    });
  });
}
