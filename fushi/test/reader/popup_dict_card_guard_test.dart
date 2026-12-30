import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 查词弹窗里每本词典是同一张面上的一段，不套卡片（查词弹窗重设计，A 排法）：横线分本、
/// 竖线分列、词典名小字吸顶。父 `.category-body` 只用 column-gap（禁 row-gap / gap，否则与
/// 每本自己的上间距叠成双倍）；长按选词典的 `.dict-label.selected` 不丢。
void main() {
  late String css;

  setUpAll(() {
    css = File('assets/popup/popup.css').readAsStringSync();
  });

  /// 抽取选择器规则块内容（单层花括号，popup 这些规则无嵌套；box-shadow 的逗号在花括号内
  /// 不影响）。用行首锚定避免匹配到 `> .glossary-group {` 之类后代规则。
  String ruleBody(String selectorPattern) {
    final RegExp re = RegExp(r'(?:^|\n)' + selectorPattern + r'\s*\{([^}]*)\}');
    final RegExpMatch? m = re.firstMatch(css);
    expect(
      m,
      isNotNull,
      reason: '选择器规则块应存在于 assets/popup/popup.css: $selectorPattern',
    );
    return m!.group(1)!;
  }

  test('词典之间只用细线分隔，不再是卡片：无底、无圆角、无投影', () {
    final String body = maskCssComments(ruleBody(r'\.glossary-group'));
    for (final String property in <String>[
      'background',
      'border-radius',
      'box-shadow',
      'border',
    ]) {
      expect(
        RegExp('(^|[;{\\s])$property\\s*:').hasMatch(body),
        isFalse,
        reason: '词典不套卡片，不该有 $property',
      );
    }
    expect(body, contains('border-top: 1px solid transparent'));
    expect(
      RegExp(r'min-width\s*:\s*0').hasMatch(body),
      isTrue,
      reason: 'min-width:0 防止长义项把 grid track 撑宽溢出弹窗',
    );
    expect(
      ruleBody(
        r'\.glossary-section > \.category-body > \.glossary-group \+ \.glossary-group',
      ),
      contains('border-top-color: var(--fushi-hair)'),
    );
    expect(
      ruleBody(
        r'\.glossary-section > \.category-body > \.glossary-group\[data-column-first\]',
      ),
      contains('border-top-color: transparent'),
      reason: '每列第一本上方没有东西可隔',
    );
  });

  test('列间是细竖线，画在列距正中（与 masonryGap 同源）', () {
    final String body = maskCssComments(
      ruleBody(r'\.glossary-section\s*>\s*\.category-body'),
    );
    expect(body, contains('column-gap: 24px'));
    expect(body, contains('background-position-x: -12px'));
    expect(body, contains('var(--fushi-hair)'));
    expect(
      File('assets/popup/popup.js').readAsStringSync(),
      matches(RegExp(r'function masonryGap\(\) \{[^}]*return 24;')),
    );
  });

  test('parent 仍只用 column-gap，不引入会双倍间距的 row-gap/gap', () {
    final String body = ruleBody(r'\.glossary-section\s*>\s*\.category-body');
    expect(
      RegExp(r'column-gap\s*:').hasMatch(body),
      isTrue,
      reason: '多列布局只用 column-gap',
    );
    expect(
      RegExp(r'(^|[^-])row-gap\s*:').hasMatch(body),
      isFalse,
      reason: 'row-gap 会与每本自己的上间距叠成双倍行距',
    );
    expect(
      RegExp(r'(^|[;{\s])gap\s*:').hasMatch(body),
      isFalse,
      reason: 'gap 简写含 row-gap，同样会双倍行距',
    );
  });

  test('.dict-label 是吸顶的小字行，不带底色边框', () {
    final String body = ruleBody(r'\.dict-label');
    expect(body, contains('font-size: 12.5px'));
    expect(body, isNot(contains('background')));
    expect(body, isNot(contains('border')));
    expect(
      ruleBody(
        r'\.glossary-section > \.category-body > \.glossary-group > \.dict-label',
      ),
      contains('position: sticky'),
    );
  });

  test('.dict-label.selected 长按选词典视觉语义保留，不被一并删掉', () {
    expect(
      ruleBody(r'\.dict-label\.selected'),
      contains('text-decoration: underline'),
      reason: '词典名静息就是强调色加粗，选为制卡首选词典靠粗下划线区分',
    );
  });

  test('首卡不被等高拉伸：.category-body grid 显式 align-items:start (BUG-683)', () {
    final int start = css.indexOf('.glossary-section > .category-body {');
    expect(start, isNonNegative, reason: 'in-app grid 容器规则必须存在');
    final int end = css.indexOf('}', start);
    expect(end, greaterThan(start));
    final String rule = maskCssComments(css.substring(start, end));
    expect(
      RegExp(r'align-items\s*:\s*start').hasMatch(rule),
      isTrue,
      reason:
          '首卡偏高根因 = grid 默认 align-items:stretch 把同行卡片拉到最高；'
          '必须显式 align-items:start 让卡片取自然内容高度',
    );
    expect(
      RegExp(r'align-items\s*:\s*stretch').hasMatch(rule),
      isFalse,
      reason: '不得回退 stretch，否则首卡又被拉伸出空白玻璃盒',
    );
    // 仍是 --dict-columns 驱动的多列 grid（TODO-776/1357 未被破坏）。
    expect(rule.contains('display: grid'), isTrue);
    expect(rule.contains('repeat(var(--dict-columns'), isTrue);
  });

  test('描边卡不钉死高度，取自然内容高度 (BUG-683)', () {
    final String body = maskCssComments(ruleBody(r'\.glossary-group'));
    expect(
      RegExp(r'(^|[;{\s])height\s*:').hasMatch(body),
      isFalse,
      reason: '卡片不能钉死 height，否则内容高度失真、又回到等高观感',
    );
    expect(
      RegExp(r'min-height\s*:').hasMatch(body),
      isFalse,
      reason: '卡片不能设 min-height 强制等高',
    );
  });

  // ─── merged verbatim from popup_css_inline_block_guard_test.dart ───
  /// TODO-350 守卫：三省堂等词典的 pitch inline SVG 不独占行，依赖 popup.css 里
  /// `.gloss-image-scroll` 的 `display: inline-block`（若改回 `block`，inline pitch SVG
  /// 会被推成独占行 = 复现 TODO-350）。此前只有 JS 守卫
  /// (test/utils/misc/popup_asset_behavior_test.js) 断言该不变量，但 JS 守卫不进 CI
  /// （CI 只跑 flutter test 的 .dart），改回 block 时 CI 仍假绿。本 Dart 守卫在 CI 真跑。
  test(
    'popup.css .gloss-image-scroll keeps display:inline-block + overflow-x:auto (TODO-350)',
    () {
      final RegExpMatch? rule = RegExp(
        r'\.gloss-image-scroll\s*\{([^}]*)\}',
      ).firstMatch(css);
      expect(
        rule,
        isNotNull,
        reason: '.gloss-image-scroll 规则块应存在于 assets/popup/popup.css',
      );
      final String body = rule!.group(1)!;
      expect(
        RegExp(r'display\s*:\s*inline-block').hasMatch(body),
        isTrue,
        reason:
            'TODO-350: pitch SVG 不独占行需 display:inline-block；改回 block 会让三省堂音调标记独占行',
      );
      expect(
        RegExp(r'overflow-x\s*:\s*auto').hasMatch(body),
        isTrue,
        reason: '宽图横向滚动容器需保留 overflow-x:auto',
      );
    },
  );
}
