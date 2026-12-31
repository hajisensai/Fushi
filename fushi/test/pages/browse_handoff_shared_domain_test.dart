import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/browse/browse_domain.dart';
import 'package:fushi/src/pages/implementations/browse_navigation.dart';

import '../helpers/dart_decl_ast.dart';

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
    final FunctionBody body = DartSource(source).body('_handOffFrom');
    final IfStatement decision = nodesOf<IfStatement>(body).singleWhere(
      (IfStatement branch) => sameCode(
        branch.expression.toSource(),
        '!browseHandOffRealignsSections(from, _controllerTabs[target])',
      ),
    );
    expect(
      decision.thenStatement.end,
      lessThan(callsNamed(body, 'setState').first.offset),
      reason: '决策必须在改二级状态之前',
    );
    expect(
      sameCode(
        decision.thenStatement.toSource(),
        '{ controller.animateTo(target); return; }',
      ),
      isTrue,
      reason: '不落端的分支只切顶层页签并返回，不得碰共享内容域',
    );
  });
}
