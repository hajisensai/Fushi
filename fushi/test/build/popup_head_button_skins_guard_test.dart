import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 词条头那一行的按钮在三套外观里各自怎么画（查词弹窗重设计，A 排法）。
///
/// 1. 静息只有图标：基础层无底无框；悬停 / 焦点 / 按下才显底。制卡是唯一有底的按钮
///    （特异性由 tools/browser-extension/popup-header-button-state-layer.test.js 核对）。
/// 2. Fushi（M3E）：弹簧过渡，按下时圆形变成圆角方。
/// 3. Apple：系统标签色与系统 fill，按下只变浓、不形变不缩放；制卡用 SF 字形。
/// 4. 墨水屏：纯黑白、细线悬停，按下整块反色。
/// 5. 减弱动态效果：过渡与位移归零。
///
/// 真实绘制（无底无框、触屏 44 命中区）在 popup_entry_head_harness.mjs 里跑真 Chrome 验。
void main() {
  const String contentCssPath = 'assets/browser_extension/vendor/content.css';
  // 设计系统 class 由设计系统层生成（O2：功能层的注入模板只拼接结果）。
  const String injectionPath =
      'lib/src/utils/adaptive/popup_document_skin.dart';

  final String css = maskCssComments(
    File('assets/popup/popup.css').readAsStringSync(),
  );

  /// 取出选择器恰为 [selector] 的那条规则体（前面必须紧跟上一条规则的 `}`）。
  String ruleBody(String source, String selector) {
    final RegExpMatch? m = RegExp(
      '\\}\\s*${RegExp.escape(selector)}\\s*\\{([^}]*)\\}',
    ).firstMatch(source);
    expect(m, isNotNull, reason: '缺少规则 `$selector {…}`');
    return m!.group(1)!;
  }

  test('静息只有图标，悬停 / 焦点 / 按下才显底', () {
    final String rest = ruleBody(css, '.inline-action-button');
    expect(rest, contains('border: none'));
    expect(rest, contains('background-color: transparent'));
    expect(
      rest,
      contains('width: var(--fushi-head-cell, var(--fushi-head-button))'),
    );
    expect(rest, contains('height: var(--fushi-head-button)'));
    expect(
      ruleBody(css, '.inline-action-button:where(:not(:disabled)):hover'),
      contains('background-color: var(--fushi-hover)'),
    );
    expect(
      ruleBody(
        css,
        '.inline-action-button:focus-visible,\n'
        '.inline-action-button.is-nav-focus',
      ),
      contains('outline: 2px solid var(--fushi-accent)'),
    );
    expect(
      ruleBody(css, '.inline-action-button:where(:not(:disabled)):active'),
      contains('background-color: var(--fushi-press)'),
    );
  });

  test('触屏命中区高 44、词条头里一颗宽 40', () {
    expect(
      ruleBody(
        css,
        'html.fushi-touch .entry-header,\nhtml.fushi-touch .entry-head-tools,\nhtml.fushi-touch .head-overflow',
      ),
      contains('--fushi-head-cell: 40px'),
    );
    expect(
      ruleBody(css, 'html.fushi-touch,\n.fushi-more-menu.is-touch'),
      contains('--fushi-head-button: 44px'),
    );
  });

  test('M3E：弹簧过渡 + 按下形变，颜色取 M3 色彩角色', () {
    final String vars = ruleBody(css, 'html.fushi-m3e');
    expect(vars, contains('--fushi-accent: var(--md-sys-color-primary)'));
    expect(vars, contains('var(--md-sys-motion-spring-fast-spatial)'));
    expect(
      ruleBody(
        css,
        'html.fushi-m3e .inline-action-button:where(:not(:disabled)):active',
      ),
      contains('border-radius: var(--md-sys-shape-corner-medium)'),
    );
  });

  test('Apple：系统标签色，按下只变浓，不形变不缩放', () {
    const String apple = 'html.fushi-apple:not(.eink)';
    expect(css, contains('--fushi-dim: var(--fa-secondary-label)'));
    final String active = ruleBody(
      css,
      '$apple .inline-action-button:where(:not(:disabled)):active',
    );
    expect(active.trim(), 'transform: none;');
  });

  test('墨水屏：无淡色，按下整块反色（制卡静息就是黑底，反成白底）', () {
    final String vars = ruleBody(css, 'html.eink,\n.fushi-more-menu.is-eink');
    for (final String name in <String>['dim', 'faint', 'hair', 'accent']) {
      expect(vars, contains('--fushi-$name: var(--text-color)'));
    }
    final String active = ruleBody(
      css,
      'html.eink .inline-action-button:where(:not(:disabled)):active,\n'
      '.fushi-more-menu.is-eink .fushi-more-tile:active,\n'
      '.fushi-more-menu.is-eink .fushi-more-settings:active',
    );
    expect(active, contains('background-color: var(--text-color)'));
    expect(active, contains('color: var(--background-color)'));
    expect(
      ruleBody(
        css,
        'html.eink .mine-button:not(.duplicate):where(:not(:disabled)):active',
      ),
      contains('background-color: var(--background-color)'),
    );
  });

  test('减弱动态效果：过渡归零、按下不缩放', () {
    expect(
      ruleBody(
        css,
        'html.fushi-reduced-motion .inline-action-button,\n'
        'html.fushi-reduced-motion .glossary-group > summary::before,\n'
        '.inline-action-button.no-motion,\n'
        '.no-motion .inline-action-button',
      ),
      contains('transition: none'),
    );
    expect(
      css,
      contains('html.fushi-reduced-motion .inline-action-button:active,'),
    );
  });

  test('扩展 content.css：三套外观都重根到弹窗容器', () {
    final String content = maskCssComments(
      File(contentCssPath).readAsStringSync(),
    );
    expect(content, isNot(contains('html.fushi-apple:not(.eink)')));
    for (final String skin in <String>[
      '.fushi-m3e',
      '.fushi-apple:not(.eink)',
      '.eink',
    ]) {
      expect(
        content,
        contains(':where(#entries-container)$skin .inline-action-button'),
        reason: skin,
      );
    }
  });

  test('Dart 注入按 Apple 色板 toggle fushi-apple', () {
    final String src = File(injectionPath).readAsStringSync();
    expect(src, contains('theme.extension<FushiAppleColors>() != null'));
    expect(
      src,
      contains(
        r"document.documentElement.classList.toggle('fushi-apple', $appleDesign);",
      ),
    );
  });
}
