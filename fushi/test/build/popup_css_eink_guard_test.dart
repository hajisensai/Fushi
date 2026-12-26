import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 墨水屏模式弹窗 CSS 守卫：
///  1. popup.css 必须含 `html.eink` 覆盖块（纯黑白变量 + 方角/去阴影/关动效的
///     通配压平规则），且生成的 content.css 里被正确重挂为
///     `:where(#entries-container).eink`（扩展侧同样生效）。
///  2. 花括号配平守卫——回归自真实 bug：`.ctx-adjust-button` 规则曾缺闭合 `}`，
///     CSS 错误恢复把紧随其后的整条高亮规则（当时的 `.global-lookup-ext-hit`，
///     已随剪贴板面板删除）当无效声明吞掉（高亮从未生效）。配平检查让这一类
///     「少个括号、静默吞掉后续规则」在测试层直接翻红。
///
/// flutter test cwd 是 fushi 包根。
void main() {
  const String popupCssPath = 'assets/popup/popup.css';
  const String contentCssPath = 'assets/browser_extension/vendor/content.css';

  test('popup.css braces are balanced (swallowed-rule guard)', () {
    final String css = maskCssComments(File(popupCssPath).readAsStringSync());
    final int open = '{'.allMatches(css).length;
    final int close = '}'.allMatches(css).length;
    expect(
      open,
      close,
      reason:
          'popup.css 花括号不配平（$open 个 { vs $close 个 }）——缺闭合的'
          '规则会静默吞掉下一条规则',
    );
  });

  test('popup.css carries the html.eink override block', () {
    final String css = File(popupCssPath).readAsStringSync();
    expect(css, contains('html.eink'));
    // 方角/去阴影/关动效的通配压平。
    expect(css, contains('border-radius: 0 !important'));
    // 纯黑白两向变量块。
    expect(css, contains('html.eink[data-theme="light"]'));
    expect(css, contains('html.eink[data-theme="dark"]'));
    // 线式查词高亮 + 反色原生选区。
    expect(css, contains('html.eink ::selection'));
  });

  // BUG-2434 ②：半透明黑字在墨水屏上就是抖动灰，小字尤其糊。词条头、元信息行与词典名的
  // 深浅全走 --fushi-dim / --fushi-faint / --fushi-hair，墨水屏把它们统一成正文色；这些部件
  // 静息时不许自带 opacity（那会绕过变量）。
  test('html.eink flattens dimmed text to solid black', () {
    for (final String path in <String>[
      popupCssPath,
      'assets/browser_extension/vendor/popup.css',
      '../tools/browser-extension/vendor/popup.css',
    ]) {
      final String css = maskCssComments(File(path).readAsStringSync());
      final String? vars = RegExp(
        r'html\.eink,\s*\.fushi-more-menu\.is-eink\s*\{([^}]*)\}',
      ).firstMatch(css)?.group(1);
      expect(vars, isNotNull, reason: path);
      for (final String name in <String>['dim', 'faint', 'hair']) {
        expect(vars, contains('--fushi-$name: var(--text-color)'));
      }
      for (final String selector in <String>[
        '.dict-label',
        '.entry-header-meta',
        '.glossary-group > summary::before',
        '.inline-action-button',
      ]) {
        final String? body = RegExp(
          '\\}\\s*${RegExp.escape(selector)}\\s*\\{([^}]*)\\}',
        ).firstMatch(css)?.group(1);
        expect(body, isNotNull, reason: '$path 缺 $selector');
        expect(body, isNot(contains('opacity')), reason: '$path $selector');
      }
      // 状态反馈刻意不压平：:disabled 的弱化本身就是它要传达的信息，
      // 若哪天被一条通配 opacity 规则连坐，这里应当有人重新审。
      expect(
        css,
        isNot(contains('html.eink * { opacity')),
        reason: '$path 不应用通配规则压平 opacity（会连坐 disabled / 隐藏态）',
      );
    }
  });

  test('generated content.css re-roots html.eink for the extension', () {
    final String css = File(contentCssPath).readAsStringSync();
    expect(css, contains(':where(#entries-container).eink'));
    expect(css, contains(':where(#entries-container).eink[data-theme="dark"]'));
  });
}
