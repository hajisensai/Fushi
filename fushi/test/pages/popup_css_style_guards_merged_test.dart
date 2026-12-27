import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_guard.dart';

/// 弹窗 popup.css 的静态样式守卫。
///
/// 反馈 fypA6aWBRE（BUG-6876）：跳转按钮排只有胶囊看得见、接得到点击，外层
/// `.fushi-nav` 在任何外观、任何形态下都不铺底、不画边、不拦事件，否则胶囊两侧会露出
/// 一条底色带。真 Chrome 的计算样式与命中测试在
/// `test/dictionary/popup_nav_buttons_harness.mjs`，这里锁住源规则。
void main() {
  group('popup_nav_floating_pill', () {
    late List<({String selector, String body})> rules;

    setUpAll(() {
      final String css = maskCssComments(
        File('assets/popup/popup.css').readAsStringSync(),
      );
      rules = <({String selector, String body})>[
        for (final RegExpMatch match in RegExp(
          r'([^{}]+)\{([^{}]*)\}',
        ).allMatches(css))
          for (final String selector in match.group(1)!.split(','))
            (
              selector: selector.trim().replaceAll(RegExp(r'\s+'), ' '),
              body: match.group(2)!,
            ),
      ];
    });

    /// 选中同一个元素的全部规则体合在一起（同一选择器可以分几处声明）。
    String bodyOf(String selector) {
      final String body = rules
          .where((rule) => rule.selector == selector)
          .map((rule) => rule.body)
          .join('\n');
      expect(body, isNotEmpty, reason: 'popup.css must declare $selector');
      return body;
    }

    List<String> valuesOf(String body, String property) => <String>[
      for (final RegExpMatch match in RegExp(
        '(?:^|[;\\s])$property\\s*:\\s*([^;]+)',
      ).allMatches(body))
        match.group(1)!.trim(),
    ];

    test('the outer .fushi-nav never paints or takes pointer events, in any '
        'design system or state (fypA6aWBRE)', () {
      expect(valuesOf(bodyOf('.fushi-nav'), 'pointer-events'), <String>[
        'none',
      ]);
      // 最后一段就是外层自己：`.fushi-nav`、`.fushi-nav.is-m3e`、`html.x .fushi-nav.is-eink`…
      final RegExp outer = RegExp(r'(?:^| )\.fushi-nav(?:\.[\w-]+)*$');
      final List<({String selector, String body})> outerRules = rules
          .where((rule) => outer.hasMatch(rule.selector))
          .toList();
      expect(outerRules.length, greaterThan(1));
      for (final ({String selector, String body}) rule in outerRules) {
        for (final String property in const <String>[
          'background',
          'background-color',
        ]) {
          expect(
            valuesOf(rule.body, property),
            everyElement(anyOf('transparent', 'none')),
            reason: '${rule.selector} must not paint a strip around the pill',
          );
        }
        expect(
          valuesOf(rule.body, 'pointer-events'),
          everyElement('none'),
          reason:
              '${rule.selector} must let taps outside the pill reach the '
              'definitions underneath',
        );
        expect(
          RegExp(
            r'(?:^|[;\s])(?:border(?:-[a-z]+)?|box-shadow)\s*:',
          ).hasMatch(rule.body),
          isFalse,
          reason: '${rule.selector} must not draw a line or shadow',
        );
      }
    });

    test('the M3E pill takes pointer events and carries an elevation shadow '
        '(fypA6aWBRE)', () {
      expect(valuesOf(bodyOf('.fushi-nav-pill'), 'pointer-events'), <String>[
        'auto',
      ]);
      final String surface = bodyOf(
        '.fushi-nav.is-m3e .fushi-nav-pill::before',
      );
      expect(
        valuesOf(surface, 'background-color').single,
        contains('--md-sys-color-secondary-container'),
      );
      expect(
        valuesOf(surface, 'box-shadow').single,
        matches(RegExp(r'^var\(--md-sys-elevation-level[23]\)$')),
        reason: 'the floating pill must separate from the text scrolling under',
      );
    });

    test('the e-ink pill is an opaque, outlined surface without a shadow', () {
      final String surface = bodyOf(
        '.fushi-nav.is-eink .fushi-nav-pill::before',
      );
      expect(valuesOf(surface, 'background'), <String>[
        'var(--background-color)',
      ]);
      expect(valuesOf(surface, 'border'), <String>[
        '1px solid var(--text-color)',
      ]);
      expect(valuesOf(surface, 'box-shadow'), <String>['none']);
    });
  });
}
