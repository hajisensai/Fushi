import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 词头元数据行的注音预留（padding-top）必须跟词头字号走同一个变量。
///
/// 词头字号只有一个来源：`.entry-header` 上的 `--fushi-headword-size`（基础层 26px，
/// M3E / Apple 层在自己的 `.entry-header` 上覆盖）。元数据行的预留只在基础层写一条、
/// 读这个变量，各设计系统层不另写覆盖，也不写字面字号 / 第二个变量名。
void main() {
  final String css = maskCssComments(
    File('assets/popup/popup.css').readAsStringSync(),
  );

  test('词头字号不另设第二个变量', () {
    expect(css, isNot(contains('--fushi-m3e-headword-size')));
  });

  test('元数据行注音预留只有一条，读 --fushi-headword-size', () {
    final RegExp rule = RegExp(
      r'([^{}]*\.entry-header-meta)\s*\{([^}]*padding-top:[^}]*)\}',
    );
    final List<RegExpMatch> hits = rule
        .allMatches(css)
        .where((RegExpMatch m) => m.group(1)!.contains('.entry-header:not('))
        .toList();
    expect(hits, hasLength(1), reason: '注音预留只在基础层写一次，各层继承变量');
    final String body = hits.single.group(2)!;
    expect(
      body,
      contains('calc(var(--fushi-headword-size) * 0.66)'),
      reason: '预留必须随词头字号变量走，不写字面字号',
    );
  });

  test('.expression 的字号读同一个变量', () {
    final RegExp sized = RegExp(r'\.expression\s*\{([^}]*)\}');
    int seen = 0;
    for (final RegExpMatch m in sized.allMatches(css)) {
      final RegExpMatch? f = RegExp(
        r'(?<![-\w])font-size:\s*([^;]+);',
      ).firstMatch(m.group(1)!);
      if (f == null) continue;
      final String sel = css.substring(0, m.start).split('}').last;
      if (sel.contains('source') || sel.contains('ruby')) continue;
      if (!m.group(0)!.startsWith('.expression') &&
          !sel.contains('html.fushi-')) {
        continue;
      }
      seen++;
      expect(f.group(1), contains('var(--fushi-headword-size)'));
    }
    expect(seen, greaterThanOrEqualTo(3), reason: '基础 / M3E / Apple 三层');
  });
}
