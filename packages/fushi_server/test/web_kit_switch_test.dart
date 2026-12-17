// BUG-6219：`span.switch` 原本只在 flex 的 label.switch-row 里才有尺寸，放进表格单元格（SRS「提供」列）
// 就塌成 0×0：只剩一个点 + 一个灰圆，透明的 1px input 也没有命中区，点不动。
// 开关必须自给自足：自己是定尺寸的行内块，透明 input 铺满整个开关当命中区——放在哪都能显示、能点。
import 'package:fushi_server/src/admin/web_kit.g.dart';
import 'package:test/test.dart';

/// 取 [css] 里选择器恰为 [selector] 的第一条规则体。
String _ruleBody(String css, String selector) {
  final int start = css.indexOf('$selector {');
  expect(start, isNot(-1), reason: '找不到规则 $selector');
  final int open = css.indexOf('{', start);
  return css.substring(open + 1, css.indexOf('}', open));
}

void main() {
  final String css = kWebKitFiles['material.css']!;

  test('span.switch 自己是定尺寸的行内块，不靠 flex 父级撑开', () {
    final String box = _ruleBody(css, ':root .switch');
    expect(box, contains('display: inline-block;'));
    expect(box, contains('width: 46px;'));
    expect(box, contains('height: 28px;'));
  });

  test('透明 input 铺满整个开关当命中区，不是 1px', () {
    final String input = _ruleBody(css, ':root .switch input');
    expect(input, contains('inset: 0;'));
    expect(input, contains('width: 100%;'));
    expect(input, contains('height: 100%;'));
    expect(input, contains('cursor: pointer;'));
    expect(input, isNot(contains('width: 1px;')));
  });
}
