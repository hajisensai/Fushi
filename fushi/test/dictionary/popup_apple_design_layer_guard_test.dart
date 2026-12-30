import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 词典弹窗 Apple 设计系统视觉层（用户 2026-11-26「cupertino 词典弹窗按 Apple 设计重做，
/// 不要影响 material」）的源码守卫。popup.css 跑在 WebView 里，headless 测不到真实绘制，
/// 这里锁住三条契约：
///
/// - 隔离：凡是提到 `fushi-apple` 的规则都以 `html.fushi-apple:not(.eink)` 开头——
///   M3E / 墨水屏不挂；根只看设计系统、不带 `fushi-glass-host`（用户 2026-11-29：桌面全局
///   查词窗与扩展、app 内弹窗同一层，宿主透不透明不影响设计系统外观）；
/// - 浏览器扩展（用户 2026-11-26「一个 material 一个 cupertino」）：Cupertino 风格下 theme.js
///   给弹窗容器挂同一对 class，生成器把 Apple 层重根到 `:where(#entries-container)`，与 app 同一套；
/// - SF 图标：Apple 下 popup.js 出 CupertinoIcons 字形（制卡钮也是），Material 保持原样；
void main() {
  final String css = maskCssComments(
    File('assets/popup/popup.css').readAsStringSync(),
  );

  String ruleBody(String selector) {
    final int at = css.indexOf('$selector {');
    expect(at, isNonNegative, reason: '缺少规则：$selector');
    final int open = css.indexOf('{', at);
    return css.substring(open + 1, css.indexOf('}', open));
  }

  test('every fushi-apple selector is rooted at the design-system class', () {
    final RegExp rule = RegExp(r'([^{}]+)\{');
    final List<String> leaks = <String>[];
    for (final RegExpMatch m in rule.allMatches(css)) {
      for (final String sel in m.group(1)!.split(',')) {
        final String s = sel.trim();
        if (!s.contains('fushi-apple')) continue;
        if (!s.startsWith('html.fushi-apple:not(.eink)')) leaks.add(s);
      }
    }
    expect(leaks, isEmpty);
    expect(css, isNot(contains('html.fushi-glass-host.fushi-apple')));
  });

  final String js = File('assets/popup/popup.js').readAsStringSync();

  String jsFunction(String signature) {
    final int at = js.indexOf(signature);
    expect(at, isNonNegative, reason: '缺少 $signature');
    return js.substring(at, js.indexOf('\n}\n', at));
  }

  test('Apple design system renders SF glyphs, Material keeps its paths', () {
    final String table = js.substring(
      js.indexOf('const APPLE_ICON_PATHS = {'),
      js.indexOf('\n};\n', js.indexOf('const APPLE_ICON_PATHS = {')),
    );
    final int iconsAt = js.indexOf('const ICON_PATHS = {');
    final String material = js.substring(iconsAt, js.indexOf('\n};', iconsAt));
    for (final RegExpMatch m in RegExp(
      r'^    (\w+):',
      multiLine: true,
    ).allMatches(material)) {
      expect(table, contains('    ${m.group(1)}: {'), reason: m.group(1));
    }
    for (final String name in <String>['mined', 'latest', 'remote']) {
      expect(table, contains('    $name: {'), reason: name);
    }
    final String iconSvg = jsFunction('function iconSvg(name)');
    expect(iconSvg, contains('__fushiAppleIcons() ? APPLE_ICON_PATHS[name]'));
    expect(iconSvg, contains('ICON_PATHS[name]'));
    final String mine = jsFunction('function __fushiPaintMineGlyph(button)');
    expect(mine, contains('iconSvg(glyph)'));
    expect(mine, contains("'✓↩︎'"), reason: 'Material / 墨水屏保留 TODO-1325 的文本标记');
    expect(
      ruleBody(
        'html.fushi-apple:not(.eink) .mine-button:not(.duplicate)::after',
      ).trim(),
      'content: none;',
      reason: 'Apple 下不再用 ::before/::after 拼十字',
    );
  });

  test('extension Cupertino style re-roots the Apple layer onto the popup', () {
    final String theme = File(
      '../tools/browser-extension/theme.js',
    ).readAsStringSync();
    expect(theme, contains("container.classList.toggle('fushi-apple', apple)"));
    expect(
      theme,
      isNot(contains("container.classList.toggle('fushi-glass-host'")),
      reason: 'Apple 层不再依赖玻璃宿主 class',
    );
    for (final String path in <String>[
      'assets/browser_extension/vendor/content.css',
      '../tools/browser-extension/vendor/content.css',
    ]) {
      final String out = maskCssComments(File(path).readAsStringSync());
      expect(
        out,
        contains(
          ':where(#entries-container).fushi-apple:not(.eink) .inline-action-button',
        ),
        reason: path,
      );
      expect(out, isNot(contains('html.fushi-apple:not(.eink)')), reason: path);
    }
  });
}
