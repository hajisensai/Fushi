import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// BUG-6138：查词弹窗英文词头（at first glance/sight）的 g / y / p / q 下行部被裁。
///
/// `.expression-scroll` 为长词头横向滚动必须是滚动容器（裁切边界 = padding box），
/// 词头 line-height 1.2 的行盒底只比基线低约 0.16em，下行部墨迹落在盒外被裁。
/// 修法：底部透明 padding 把裁切边界往下挪，等量负 margin 抵掉布局影响。留量按词头字号算，
/// 字号只有一个来源 `--fushi-headword-size`（`.entry-header` 上声明，M3E / Apple 两层各自改它），
/// 所以凡给 `.expression` 设字号的规则都必须读这个变量——否则某一层的字号与留量脱节（Apple
/// 层曾经各写各的 clamp(26px, 7vw, 32px)，留量回落 26px、32px 字号下不足 0.25em）。无头环境
/// 渲染不出字体几何，故守卫规则本身（三镜像一致由 browser_extension_popup_parity_guard_test 另守）。
void main() {
  const List<String> sheets = <String>[
    'assets/popup/popup.css',
    'assets/browser_extension/vendor/content.css',
  ];
  final String css = maskCssComments(
    File('assets/popup/popup.css').readAsStringSync(),
  );

  String? ruleBody(String selector) => RegExp(
    '(?:^|\n)${RegExp.escape(selector)}\\s*\\{([^}]*)\\}',
  ).firstMatch(css)?.group(1);

  String? decl(String body, String property) => RegExp(
    '(?:^|[;{\\s])${RegExp.escape(property)}\\s*:\\s*([^;]+);',
  ).firstMatch(body)?.group(1)?.trim();

  /// [source] 里每条规则（选择器原文, 声明块）；@media 等嵌套块里的规则也在内。
  Iterable<(String, String)> rules(String source) =>
      RegExp(r'([^{}]*)\{([^{}]*)\}')
          .allMatches(source)
          .map((RegExpMatch m) => (m.group(1)!.trim(), m.group(2)!));

  /// 选择器列表里有没有一项的主体（最后一个复合选择器）是 [className]（可带伪类）。
  bool targets(String selectorList, String className) => selectorList
      .split(',')
      .any(
        (String selector) => RegExp(
          '\\.${RegExp.escape(className)}(?::[\\w-]+(?:\\([^)]*\\))?)*\\s*\$',
        ).hasMatch(selector.trim()),
      );

  test('.expression-scroll 底部留出下行部空间，且不改变布局高度', () {
    final String? body = ruleBody('.expression-scroll');
    expect(body, isNotNull);
    final String? padding = decl(body!, 'padding-bottom');
    final String? margin = decl(body, 'margin-bottom');
    expect(padding, isNotNull, reason: '没有底部留量，下行部墨迹会被滚动容器裁掉');
    expect(margin, isNotNull, reason: '留量必须用负 margin 抵消，否则词头行变高');
    expect(
      padding,
      contains('var(--fushi-headword-size)'),
      reason: '留量要按词头字号算，大字号下固定 px 不够',
    );
    final RegExpMatch? p = RegExp(r'\*\s*([0-9.]+)\)$').firstMatch(padding!);
    final RegExpMatch? m = RegExp(r'\*\s*-([0-9.]+)\)$').firstMatch(margin!);
    expect(p, isNotNull, reason: 'padding-bottom 形如 calc(var(...) * k)');
    expect(m, isNotNull, reason: 'margin-bottom 形如 calc(var(...) * -k)');
    expect(m!.group(1), p!.group(1), reason: 'padding 与负 margin 必须等量');
    expect(
      double.parse(p.group(1)!),
      greaterThanOrEqualTo(0.25),
      reason: '常见字体下行部在基线下约 0.25em，留量不能更少',
    );
  });

  test('凡给 .expression 设字号的规则都读 --fushi-headword-size', () {
    for (final String path in sheets) {
      final String source = maskCssComments(File(path).readAsStringSync());
      int sized = 0;
      for (final (String selector, String body) in rules(source)) {
        if (!targets(selector, 'expression')) continue;
        final String? size = decl(body, 'font-size');
        if (size == null) continue;
        sized++;
        expect(
          size,
          contains('var(--fushi-headword-size)'),
          reason: '$path：`$selector` 另给了词头字号，下行部留量跟不上它',
        );
      }
      expect(sized, greaterThan(0), reason: '$path：找不到 .expression 的字号规则');
    }
  });

  test('词头字号只在 .entry-header 上声明，基础层与 M3E / Apple 两层都接', () {
    for (final String path in sheets) {
      final String source = maskCssComments(File(path).readAsStringSync());
      expect(
        source,
        isNot(contains('--fushi-m3e-headword-size')),
        reason: '$path：词头字号不另设第二个变量',
      );
      final List<String> declaring = <String>[
        for (final (String selector, String body) in rules(source))
          if (decl(body, '--fushi-headword-size') != null) selector,
      ];
      for (final String selector in declaring) {
        expect(
          targets(selector, 'entry-header'),
          isTrue,
          reason: '$path：`$selector` 在 .entry-header 之外声明词头字号',
        );
      }
      for (final String layer in <String>['fushi-m3e', 'fushi-apple']) {
        expect(
          declaring.where(
            (String s) => s.contains(layer) && targets(s, 'entry-header'),
          ),
          isNotEmpty,
          reason: '$path：$layer 层没有在 .entry-header 上给出自己的词头字号',
        );
      }
      expect(
        declaring.where(
          (String s) => !s.contains('fushi-m3e') && !s.contains('fushi-apple'),
        ),
        isNotEmpty,
        reason: '$path：基础层没有词头字号',
      );
    }
  });

  test('没有别的 .expression-scroll 规则把底部留量清掉', () {
    final Iterable<RegExpMatch> rules = RegExp(
      r'([^{}]*\.expression-scroll[^{}]*)\{([^}]*)\}',
    ).allMatches(css);
    for (final RegExpMatch r in rules) {
      final String selector = r.group(1)!.trim();
      if (selector == '.expression-scroll') continue;
      expect(
        RegExp(
          r'(^|[;\s])(padding|padding-bottom|margin|margin-bottom)\s*:',
        ).hasMatch(r.group(2)!),
        isFalse,
        reason: '规则 `$selector` 覆盖了底部留量 / 负 margin',
      );
    }
  });
}
