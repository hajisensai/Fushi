import 'dart:io';

import 'package:fushi/src/pages/implementations/browse_navigation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/browse/browse_domain.dart';

/// PR #1735 / 2026-12-25 重设计：发现与在线源（来源 / 扩展）共用一份内容域
/// （`BrowseSelection.domain`）。二级越界横滑接力时若按「往后首段 / 往前末段」改这份
/// 共享域，被拖那一页的二级 TabController 会在拖动途中被改下标，而 TabBarView 拖动中
/// 不跟随跳页，大标题与页面就此错位；切页签还会丢掉用户选的域。
///
/// 真 widget 路径要起 Mihon / LNReader manager（`BrowseOnlineSourcesView` 一挂就
/// 碰 `databaseDirectory`），故这里钉决策函数 + `_handOffFrom` 的源码形态。
void main() {
  test('发现 / 在线源之间、以及从下载接力出来，都不改共享内容域', () {
    const List<BrowseTab> domainTabs = <BrowseTab>[
      BrowseTab.discover,
      BrowseTab.sources,
      BrowseTab.extensions,
    ];
    for (final BrowseTab to in domainTabs) {
      for (final BrowseTab from in BrowseTab.values) {
        expect(
          browseHandOffRealignsSections(from, to),
          isFalse,
          reason: '$from -> $to',
        );
      }
    }
  });

  test('接力进「下载」照常按衔接方向落端', () {
    for (final BrowseTab from in <BrowseTab>[
      BrowseTab.discover,
      BrowseTab.sources,
      BrowseTab.extensions,
    ]) {
      expect(
        browseHandOffRealignsSections(from, BrowseTab.downloads),
        isTrue,
        reason: '$from -> downloads',
      );
    }
  });

  test('_handOffFrom 在改任何二级状态之前先问决策函数，不落端时只切顶层页签', () {
    final String source = File(
      'lib/src/pages/implementations/browse_page.dart',
    ).readAsStringSync();
    final int start = source.indexOf('void _handOffFrom(BrowseTab from');
    expect(start, greaterThanOrEqualTo(0), reason: '找不到 _handOffFrom');
    final int end = source.indexOf('\n  }\n', start);
    final String body = source.substring(start, end);

    final int decision = body.indexOf(
      'browseHandOffRealignsSections(from, _controllerTabs[target])',
    );
    final int setState = body.indexOf('setState(');
    expect(decision, greaterThanOrEqualTo(0), reason: '接力必须经决策函数');
    expect(setState, greaterThan(decision), reason: '决策必须在改二级状态之前');

    final String earlyReturn = body.substring(decision, setState);
    expect(
      earlyReturn.contains('controller.animateTo(target);') &&
          earlyReturn.contains('return;'),
      isTrue,
      reason: '不落端的分支只切顶层页签并返回，不得碰共享内容域',
    );
    expect(earlyReturn.contains('_selection'), isFalse);
  });
}
