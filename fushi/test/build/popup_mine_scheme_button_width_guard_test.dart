import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// BUG-6275：查词弹窗里额外的制卡按钮（「+名字」，`.mine-scheme-button`）在 M3E 设计
/// 系统下名字被两头裁掉（「Audio video」只剩「udio vid」）。
///
/// 根因：每套设计系统的头部规则 `<层> .header-buttons > .inline-action-button` 都把头部
/// 按钮画成定宽图标按钮（M3E 40px 圆、Apple 44pt 圆）。方案按钮是文字按钮，Apple 层给它
/// 单独放开了 `width: auto`，M3E 层没有，于是名字塞进一个圆里、居中后两头被裁。
///
/// 按类守卫：凡是给头部按钮定了宽的设计层，都必须有一条同前缀的
/// `.inline-action-button.mine-scheme-button` 规则把宽度放开；基础层给方案按钮封顶并用
/// 省略号收尾（名字再长也不会把整排按钮挤出弹窗、也不会无提示地被裁）。新加一套设计层
/// 忘了放开，这里就红。
///
/// flutter test cwd 是 fushi 包根。
void main() {
  const String headerSuffix = ' .header-buttons > .inline-action-button';
  const String schemeSuffix = '$headerSuffix.mine-scheme-button';

  late String css;
  setUpAll(() {
    css = maskCssComments(File('assets/popup/popup.css').readAsStringSync());
  });

  /// 选择器恰为 [selector] 的规则体；前面紧跟上一条规则的 `}`，避免逗号选择器组里
  /// 的某一个被当成独立规则命中。
  RegExpMatch? ruleMatch(String selector) => RegExp(
    '\\}\\s*${RegExp.escape(selector)}\\s*\\{([^}]*)\\}',
  ).firstMatch(css);

  String ruleBody(String selector) {
    final RegExpMatch? m = ruleMatch(selector);
    expect(m, isNotNull, reason: '缺少规则 `$selector {…}`');
    return m!.group(1)!;
  }

  String? declaration(String body, String property) => RegExp(
    '(?:^|[;\\s])${RegExp.escape(property)}\\s*:\\s*([^;]+);',
  ).firstMatch(body)?.group(1)?.trim();

  test('凡给头部按钮定宽的设计层，都给方案按钮放开宽度', () {
    // `<前缀> .header-buttons > .inline-action-button {`，前缀即设计层（html.fushi-m3e、
    // html.fushi-apple:not(.eink) …）。逗号组里的同名选择器也算（Apple 层与
    // .ctx-adjust-button 共用一条规则）。
    final RegExp header = RegExp(
      '(?:^|[},]\\s*)(html[^{},]*?)${RegExp.escape(headerSuffix)}\\s*(?:,[^{]*)?\\{([^}]*)\\}',
      multiLine: true,
    );
    final List<String> fixedWidthLayers = <String>[
      for (final RegExpMatch m in header.allMatches(css))
        if (RegExp(r'(?:^|[;\s])width\s*:\s*(?!auto)').hasMatch(m.group(2)!))
          m.group(1)!.trim(),
    ];
    expect(
      fixedWidthLayers,
      containsAll(<String>['html.fushi-m3e', 'html.fushi-apple:not(.eink)']),
      reason: '前提：M3E 与 Apple 两层都给头部按钮定了宽（否则本守卫取样失效）',
    );
    for (final String layer in fixedWidthLayers) {
      final String body = ruleBody('$layer$schemeSuffix');
      expect(
        declaration(body, 'width'),
        'auto',
        reason: '`$layer` 给头部按钮定了宽，方案按钮（文字按钮）必须放开成 width: auto',
      );
    }
  });

  test('基础层：方案按钮封顶宽度，超长名字用省略号收尾', () {
    final String body = ruleBody('.inline-action-button.mine-scheme-button');
    expect(declaration(body, 'max-width'), isNotNull);
    expect(declaration(body, 'overflow'), 'hidden');
    expect(declaration(body, 'text-overflow'), 'ellipsis');
    expect(
      declaration(body, 'display'),
      'inline-block',
      reason: 'text-overflow 不作用于弹性盒的匿名文字项，必须是块级盒',
    );
  });

  test('M3E：药丸静息圆角是真实像素，排在按压规则之前，按下时半径不钳成 0（同 BUG-3308）', () {
    const String m3eScheme = 'html.fushi-m3e$schemeSuffix';
    const String m3eActive =
        'html.fushi-m3e$headerSuffix:where(:not(:disabled)):active';
    final String body = ruleBody(m3eScheme);
    expect(
      declaration(body, 'border-radius'),
      'calc(var(--fushi-m3e-action-size) / 2)',
      reason: '不能用 999px 哨兵值：弹簧过冲会把它插值成负数、钳成直角',
    );
    expect(
      ruleMatch(m3eScheme)!.start,
      lessThan(ruleMatch(m3eActive)!.start),
      reason: '两条规则优先级相同，方案按钮规则必须在前，按下形变才由 :active 接管',
    );

    // 数值核对：最小按钮边长 32px → 静息半径 16px，按到 corner-medium，峰值过冲仍 > 0。
    String token(String name) => RegExp(
      '${RegExp.escape(name)}\\s*:\\s*([^;]+);',
    ).firstMatch(css)!.group(1)!.trim();
    final double pressed = double.parse(
      token('--md-sys-shape-corner-medium').replaceAll('px', ''),
    );
    final RegExpMatch curve = RegExp(
      r'cubic-bezier\(\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)\s*,\s*([\d.]+)\s*\)',
    ).firstMatch(token('--md-sys-motion-spring-fast-spatial'))!;
    final double y1 = double.parse(curve.group(2)!);
    final double y2 = double.parse(curve.group(4)!);
    double peak = 0;
    for (int i = 0; i <= 2000; i++) {
      final double t = i / 2000;
      peak = math.max(
        peak,
        3 * math.pow(1 - t, 2) * t * y1 +
            3 * (1 - t) * t * t * y2 +
            math.pow(t, 3),
      );
    }
    const double rest = 32 / 2;
    expect(rest + (pressed - rest) * peak, greaterThan(0));
  });

  test('M3E：方案按钮的已制卡 / 最新可改态与「+」同一套颜色', () {
    for (final String state in <String>['duplicate', 'latest']) {
      final RegExpMatch? m = RegExp(
        'html\\.fushi-m3e \\.header-buttons > \\.mine-button\\.$state,\\s*'
        'html\\.fushi-m3e \\.header-buttons > \\.mine-scheme-button\\.$state\\s*\\{',
      ).firstMatch(css);
      expect(m, isNotNull, reason: 'M3E 方案按钮缺 `.$state` 态（与「+」共用一条规则）');
    }
  });
}
