import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 词头元数据行的注音预留（padding-top）必须跟词头字号走同一个变量。
///
/// 词头字号只有一个来源：`.entry-header` 上的 `--fushi-headword-size`（基础层 26px，
/// M3E / Apple 层在自己的 `.entry-header` 上覆盖）。元数据行的预留只在基础层写一条、
/// 读这个变量，各设计系统层不另写覆盖，也不写字面字号。
///
/// 「词头字号不另设第二个变量」「凡给 `.expression` 设字号的规则都读这个变量」由
/// `popup_headword_descender_clip_bug6055_test.dart` 对全部弹窗样式表一并守，这里不重复。
void main() {
  final String css = maskCssComments(
    File('assets/popup/popup.css').readAsStringSync(),
  );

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
}
