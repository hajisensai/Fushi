import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// BUG-2119：视频页退出汇聚点里，落库与 pop 之间不得再出现任何 `await`。
///
/// 真机现场：`await flushPosition()` 在连接被毒化后永远抛错 / 永不完成，
/// `nav.pop()` 永远到不了，Esc / 返回箭头 / 手柄 B / 系统返回一起失灵。
/// 退出必须走 [exitAfterPersist]（同步发起落库、无条件 pop）。
void main() {
  test('_handleBackOrExit 只经 exitAfterPersist 退出，不 await 落库', () {
    final String source = File(
      'lib/src/pages/implementations/video_fushi_page.dart',
    ).readAsStringSync();
    final String back = maskComments(
      methodBody(source, 'Future<void> _handleBackOrExit() async'),
    );
    // 退出动作抽成了 _exitVideoPage（网页档离开观看页回浏览器也走它）。
    expect(back, contains('_exitVideoPage();'));
    expect(back, isNot(contains('await ')));
    final String body = maskComments(
      methodBody(source, 'void _exitVideoPage()'),
    );

    expect(body, contains('exitAfterPersist('));
    expect(body, contains('exit: nav.pop'));
    expect(
      body,
      isNot(contains('await ')),
      reason: '退出路径上任何 await 都会把「能不能离开页面」押在一次异步操作上',
    );
    expect(
      body,
      isNot(contains('if (mounted) nav.pop()')),
      reason: '旧形态：先 await 落库再看 mounted 决定 pop',
    );
  });

  test('换集（episode.part）同样不 await 落库，走 persistInBackground', () {
    final String source = File(
      'lib/src/pages/implementations/video_fushi/episode.part.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    final String structural = maskCommentsAndStrings(source);
    // persistInBackground 每次调用的实参区间。
    final List<EnclosingCall> background = <EnclosingCall>[
      for (final Match m in identifierCall(
        'persistInBackground',
        allowNamedConstructor: false,
      ).allMatches(structural))
        enclosingCall(source, m.end),
    ];
    expect(background, isNotEmpty, reason: '换集必须经 persistInBackground 落库');
    // 换集有本地 / 网页档 / 远端几条落库分支：可以合成一次 persistInBackground 里
    // 按来源分派，也可以各写一次；不变式是**每一条**都落在 persistInBackground 的
    // 实参里——三条缺一不可。
    for (final String persist in <String>[
      '_recordLocalProgress',
      '_recordWebProgress',
      // 远端分支此前漏在外面：守卫只查了本地那个符号，用例名却声称覆盖了整个
      // episode.part，于是远端 await 稳稳地绿着通过。
      '_recordAndReportRemoteProgress',
    ]) {
      final List<int> calls = <int>[
        for (final Match m in identifierCall(
          persist,
          allowNamedConstructor: false,
        ).allMatches(structural))
          m.start,
      ];
      expect(calls, isNotEmpty, reason: '换集的 `$persist` 落库分支必须还在');
      for (final int at in calls) {
        expect(
          background.any((EnclosingCall c) => at > c.start && at < c.end),
          isTrue,
          reason:
              '换集前 `$persist` 落库必须经 persistInBackground（不等落库）：'
              '连接被毒化时换集按钮 / 剧集列表 / 连播全部卡死',
        );
      }
      expect(
        RegExp(
          r'(?<![A-Za-z0-9_$])await\s+' + RegExp.escape(persist) + r'\s*\(',
        ).hasMatch(structural),
        isFalse,
        reason: '换集前 `await $persist(` 落库：连接被毒化时换集按钮 / 剧集列表 / 连播全部卡死',
      );
    }
  });
}
