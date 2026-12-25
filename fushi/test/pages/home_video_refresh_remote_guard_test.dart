import 'package:analyzer/dart/ast/ast.dart'
    show
        AssignmentExpression,
        AstNode,
        CompilationUnit,
        FunctionBody,
        IfStatement;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/pages/implementations/home_video_page.dart'
    show videoLibraryNeedsHeaderRefresh;

import '../helpers/dart_decl_ast.dart'
    show
        DartSource,
        DeclKind,
        countExpressions,
        hasStatement,
        identifiersIn,
        nodesOf,
        sameCode;

bool _isGatedByIfIdentifier(AstNode node, AstNode stopAt, String identifier) {
  for (
    AstNode? current = node.parent;
    current != null && current != stopAt;
    current = current.parent
  ) {
    if (current is IfStatement &&
        identifiersIn(current.expression).contains(identifier)) {
      return true;
    }
  }
  return false;
}

/// 根因守卫（BUG-894：互联远端视频看完返回即重拉列表）。
///
/// 症状——连远端视频，点进去看一段（>0 秒）再返回，远端视频卡整片闪空、重新联网
/// 拉取。真根因：从播放器返回走 `_open()` → `_refresh()`，而旧 `_refresh()` 无条件
/// `_remoteFuture = _loadRemoteVideos()` 连带重换远端 future；远端那层 FutureBuilder
/// 无缓存顶值，future 一换 snapshot.data 归 null → 远端卡清空重拉。远端清单不因本地
/// 播放而变，此重拉纯属多余。
///
/// 修复——`_refresh({bool remote = false})` 默认只刷本地；只有真正改变远端来源的
/// `_openManageSources` 传 `remote: true`；远端显式刷新仍由下拉 `_pullToRefresh` 承担。
///
/// HomeVideoPage 运行时表面在 headless 测试里无法稳定挂载（AppModel 未初始化），故
/// 这里用源码扫描锁住不变式：`_refresh` 的远端重拉必须门控在 `remote` 之后，且从
/// 播放器返回的刷新是本地 `_refresh()`（不带 `remote: true`）。
void main() {
  final DartSource ast = DartSource.library(
    'lib/src/pages/implementations/home_video_page.dart',
  );

  test('_refresh 带 remote 开关且默认关（本地刷新不重拉远端）', () {
    final String decl = ast.declarationCode(
      '_refresh',
      owner: '_HomeVideoPageState',
      kind: DeclKind.method,
    );
    expect(
      decl.contains('void _refresh({bool remote = false'),
      isTrue,
      reason: '_refresh 必须有 remote 开关且默认 false，避免本地刷新连带重拉远端',
    );
  });

  test('_refresh 内远端重拉必须门控在 remote 之后', () {
    final FunctionBody refreshBody = ast.body(
      '_refresh',
      owner: '_HomeVideoPageState',
    );
    expect(
      hasStatement(
        refreshBody,
        'if (remote) setState(() => _remoteFuture = _loadRemoteVideos());',
      ),
      isTrue,
      reason: '_refresh 里远端重拉必须门控在 remote 之后（默认路径不重拉）',
    );
    // 断言方法体里每一处 _remoteFuture 赋值都在 if (remote) 门控下（无无条件重换）。
    final List<AssignmentExpression> remoteWrites = <AssignmentExpression>[
      for (final AssignmentExpression assign in nodesOf<AssignmentExpression>(
        refreshBody,
      ))
        if (sameCode(assign.leftHandSide.toSource(), '_remoteFuture')) assign,
    ];
    expect(
      remoteWrites,
      hasLength(1),
      reason: '_refresh 应恰有 1 处 _remoteFuture 赋值',
    );
    expect(
      _isGatedByIfIdentifier(remoteWrites.single, refreshBody, 'remote'),
      isTrue,
      reason: '_refresh 不得有无条件的 _remoteFuture 重换（回归即恢复闪空重拉）',
    );
  });

  test('从播放器返回后的刷新不碰远端清单（BUG-2376 后改走窄刷新）', () {
    // _open() 返回后刷新继续观看 hero / 进度，只需本地。BUG-2376 起这条路径从
    // 全量 `_refresh()` 收窄为 `_refreshAfterPlayback()`（只重读书架 + 最近观看），
    // 本守卫钉的是「不重拉远端」这个不变式，不是当年那一行的写法。
    final FunctionBody openBody = ast.body(
      '_open',
      owner: '_HomeVideoPageState',
    );
    final String openCode = ast.code(openBody);
    expect(
      hasStatement(openBody, 'if (mounted) _refreshAfterPlayback();'),
      isTrue,
      reason: '播放器返回只刷本地，不得传 remote: true',
    );
    expect(
      openCode.contains('_refresh(remote: true)'),
      isFalse,
      reason: '播放器返回不得重拉远端清单',
    );
    // 窄刷新自身也不得碰远端 future——远端清单不因本地播放而变。
    final String narrowBody = ast.bodyCode(
      '_refreshAfterPlayback',
      owner: '_HomeVideoPageState',
    );
    expect(
      narrowBody.contains('_remoteFuture'),
      isFalse,
      reason: '窄刷新不得重换远端 future（回归即恢复 BUG-894 的闪空重拉）',
    );
  });

  test('只有 _openManageSources 传 remote: true（改变远端来源才重拉）', () {
    final FunctionBody manageSourcesBody = ast.body(
      '_openManageSources',
      owner: '_HomeVideoPageState',
    );
    expect(
      hasStatement(manageSourcesBody, 'if (mounted) _refresh(remote: true);'),
      isTrue,
      reason: '管理互联源后必须重拉远端清单（remote: true）',
    );
    // 全库里 _refresh(remote: true) 调用应恰好 1 处（仅管理源）。
    final int count = ast.units.fold<int>(
      0,
      (int sum, CompilationUnit unit) =>
          sum + countExpressions(unit, '_refresh(remote: true)'),
    );
    expect(count, 1, reason: '当前仅管理互联源需要 remote: true 刷新');
  });

  // ── BUG-2567：桌面端必须有**看得见**的手动刷新入口 ──────────────────
  //
  // 「刷新」按钮曾以「下拉刷新仍是手动同步入口」为由删掉，但那条理由在桌面端不
  // 成立：[RefreshIndicator] 只响应 ScrollBehavior.dragDevices 里的设备，而
  // Flutter 的默认集合**不含鼠标**，本页也没有任何 dragDevices 覆写。于是桌面
  // 用户手里一个手动刷新入口都没有——媒体服务器登录后清单被 TTL 挡住、或用户关掉
  // 「进影片页时自动列出」时，就彻底卡在空库上，正是用户报的「电脑版刷新不了」。

  test('页头有刷新按钮，且走的是下拉刷新同一条路径', () {
    final String header = ast.bodyCode(
      '_buildPageHeader',
      owner: '_HomeVideoPageState',
    );
    final String moreEntries = ast.bodyCode(
      '_headerMoreEntries',
      owner: '_HomeVideoPageState',
    );
    expect(
      header.contains('_headerMoreEntries('),
      isTrue,
      reason: '页头必须挂载 _headerMoreEntries（「⋯」菜单项）',
    );

    // 设计稿 #video V2：刷新是页头「⋯」的项（宽窗放得下时平铺成独立图标钮），
    // 进行中由这一项自己置灰表达（[FushiHeaderMoreEntry.busy]），不另挂一颗
    // 「进行中」刷新钮——平铺后那会是并排两颗刷新（BUG-5479）。
    expect(
      moreEntries.contains("ValueKey<String>('video-library-refresh-menu')") &&
          moreEntries.contains('onSelected: _refreshFromHeader'),
      isTrue,
      reason: '页头「⋯」必须有刷新——桌面端没有别的手动刷新入口',
    );
    expect(
      moreEntries.contains('busy: _headerRefreshBusy'),
      isTrue,
      reason: '全库枚举动辄几十秒，进行中刷新项必须置灰不可重入',
    );
    expect(
      header.contains("ValueKey<String>('video-library-refresh')") ||
          moreEntries.contains("ValueKey<String>('video-library-refresh')"),
      isFalse,
      reason: '不再另挂「进行中」刷新钮（BUG-5479：平铺后并排两颗刷新）',
    );
  });

  test('页头刷新按钮只给桌面平台（触屏下拉即入口，反馈 #7m1x-R3yOn）', () {
    expect(videoLibraryNeedsHeaderRefresh(TargetPlatform.windows), isTrue);
    expect(videoLibraryNeedsHeaderRefresh(TargetPlatform.macOS), isTrue);
    expect(videoLibraryNeedsHeaderRefresh(TargetPlatform.linux), isTrue);
    expect(videoLibraryNeedsHeaderRefresh(TargetPlatform.android), isFalse);
    expect(videoLibraryNeedsHeaderRefresh(TargetPlatform.iOS), isFalse);
  });

  test('_refreshFromHeader 只是 _pullToRefresh 加一层 busy 记账，不另写刷新逻辑', () {
    final String body = ast.bodyCode(
      '_refreshFromHeader',
      owner: '_HomeVideoPageState',
    );

    expect(
      body.contains('await _pullToRefresh();'),
      isTrue,
      reason:
          '两个刷新入口必须共用一条路径，否则手动同步 / TTL 穿透 / '
          '封面回填记账迟早在其中一边漏掉',
    );
    expect(
      body.contains('_loadRemoteVideos('),
      isFalse,
      reason: '页头刷新不得自绕一套取数（绕过去就丢了手动同步与记账清空）',
    );
  });
}
