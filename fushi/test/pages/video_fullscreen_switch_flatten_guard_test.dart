import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-839 / BUG-2043 守卫：全屏下连播/换集不得漏栈旧集页，也不得先退原生全屏再进。
///
/// 根因（BUG-839）：全屏播放时 app 全屏路由被推到 **root navigator**（`fullscreen.part.dart`
/// 的 `_pushNeutralizedVideoFullscreen`，`rootNavigator: true`），压在剧集页之上。本地换集
/// 走 `navigator.pushReplacement`——它替换的是该 navigator 的**栈顶路由**。若换集前不处理
/// 全屏路由，`pushReplacement` 会替换掉栈顶的全屏路由、把本集页漏在栈里，每连播一集残留
/// 一层 → 按 ESC 一层层回退而非退出。
///
/// BUG-839 第一版修法「先 `_exitVideoFullscreen` pop 全屏路由，再 pushReplacement」引出
/// BUG-2043：pop 经 media_kit `PopScope` 触发一次**原生退全屏**（Windows 还原窗口 + 标题栏
/// 闪现），新页就绪后再进一次——一次换集窗口尺寸来回抖两轮，偶发卡死 / 布局错位，字幕
/// 列表也随旧页丢。
///
/// 现行不变量（BUG-2043）：
/// ① `_switchEpisode` 本地分支**不再调 `_exitVideoFullscreen`**；全屏时用 `navigator.push`
///    把新页压在全屏路由之上，再用 `removeRoute` 静默摘掉旧全屏路由与本页（不经 pop →
///    不触发原生退全屏；栈仍恒平）；窗口模式仍走 `pushReplacement`。
/// ② 新页收到 `initialFullscreen: wasFullscreen` 与 `initialSubtitleListVisible`（字幕列表
///    随集常驻）。
/// ③ 新页 initState 经 `_claimHandedOverNativeFullscreen` 认领原生全屏（Windows 持有标题栏
///    owner）；就绪后压自己的全屏路由（快/慢两条就绪路径都触发）；就绪失败 / 超时 /
///    dispose 时经 `_releaseHandedOverNativeFullscreen` 亲自退原生全屏。
///
/// 撤掉任一环即转红。行为级复现需 media_kit + 全屏路由 + 真 navigator 栈，故守在最强可
/// 落地的源码层；端到端由 `integration_test/video_fullscreen_sublist_next_episode_test.dart`
/// 在 Windows 离屏 runner 兜底。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  const String state = '_VideoFushiPageState';
  final FunctionBody episode = page.body('_switchEpisode');
  final FunctionBody attempt = page.body('_attemptInitialFullscreen');
  const String relinquish = '_ownsHandedOverNativeFullscreen = false;';
  const String push = 'unawaited(navigator.push<void>(nextRoute));';

  IfStatement branch(AstNode scope, String condition) =>
      nodesOf<IfStatement>(scope).singleWhere(
        (IfStatement node) => sameCode(node.expression.toSource(), condition),
      );

  test('换集本地分支：不退全屏路由，改为 push 新页 + removeRoute 摘旧路由', () {
    expect(
      callsNamed(episode, '_exitVideoFullscreen'),
      isEmpty,
      reason: '换集不得再 pop 全屏路由（会触发原生退全屏抖动，BUG-2043）',
    );
    final Statement open = singleStatement(episode, push);
    final Statement removeFullscreen = singleStatement(
      episode,
      'rootNavigator.removeRoute<void>(oldFullscreenRoute);',
    );
    final Statement removeSelf = singleStatement(
      episode,
      'navigator.removeRoute<Object?>(currentRoute!);',
    );
    expect(
      removeFullscreen.offset,
      greaterThan(open.end),
      reason: 'push 新页后必须 removeRoute 旧全屏路由（不经 pop，栈恒平 BUG-839）',
    );
    expect(
      removeSelf.offset,
      greaterThan(removeFullscreen.end),
      reason: '摘完旧全屏路由再摘本页，避免旧页先 dispose 而全屏路由仍引用其 State',
    );
    final IfStatement replace = branch(
      episode,
      'plan.mode == EpisodeSwitchMode.replace',
    );
    expect(
      hasStatement(
        replace.thenStatement,
        'await navigator.pushReplacement<void, void>(nextRoute);',
      ),
      isTrue,
      reason: '窗口模式换集仍走 pushReplacement（栈平、行为不变）',
    );
  });

  test('退全屏改动只作用于本地分支（在远端早退之后）', () {
    final Statement remote = singleStatement(
      episode,
      'if (await _driver.switchEpisodeInPage(index, intent: intent)) return;',
    );
    expect(
      singleStatement(episode, push).offset,
      greaterThan(remote.end),
      reason: '路由接管必须在远端早退之后，只作用于本地换集分支',
    );
  });

  test('换集把全屏态与字幕列表可见性透传给新页', () {
    // 真值表由 video_episode_start_policy_test 覆盖，这里检查实参和消费点。
    final Expression plan = variableInitializerIn(episode, 'plan');
    expect(
      plan.parent?.parent?.toSource(),
      startsWith('final EpisodeSwitchPlan plan = resolveEpisodeSwitchPlan('),
    );
    expect(
      namedArgumentOf(plan, 'fullscreenRouteActive')?.toSource(),
      'oldFullscreenRoute?.isActive ?? false',
    );
    expect(
      namedArgumentOf(plan, 'ownsHandedOverNativeFullscreen')?.toSource(),
      '_ownsHandedOverNativeFullscreen',
    );
    expect(
      namedArgumentOf(plan, 'hasCurrentRoute')?.toSource(),
      'currentRoute != null',
    );
    final Expression next = callsNamed(
      variableInitializerIn(episode, 'nextRoute'),
      'neutralized',
    ).single;
    expect(
      namedArgumentOf(next, 'initialFullscreen')?.toSource(),
      'plan.handOverNativeFullscreen',
    );
    expect(
      namedArgumentOf(next, 'initialSubtitleListVisible')?.toSource(),
      '_subtitleListVisible.value',
    );
    expect(
      singleStatement(episode, relinquish).offset,
      lessThan(singleStatement(episode, push).offset),
    );
    expect(hasStatement(episode, '_initialFullscreen.settle();'), isTrue);
  });

  test('VideoFushiPage / neutralized 承载 initialFullscreen 字段并透传', () {
    expect(
      page.declarationCode(
        'initialFullscreen',
        owner: 'VideoFushiPage',
        kind: DeclKind.field,
      ),
      contains('final bool initialFullscreen;'),
    );
    expect(
      page.declarationCode('VideoFushiPage', kind: DeclKind.constructor),
      contains('this.initialFullscreen = false'),
    );
    expect(
      page.declarationCode('neutralized', owner: 'VideoFushiPage'),
      contains('bool initialFullscreen = false'),
    );
    final Expression child = callsNamed(
      page.body('neutralized', owner: 'VideoFushiPage'),
      'VideoFushiPage',
    ).single;
    expect(
      namedArgumentOf(child, 'initialFullscreen')?.toSource(),
      'initialFullscreen',
    );
  });

  test('新页首帧就绪的两条路径都触发重进全屏', () {
    for (final String name in <String>['_promoteVideoReady', '_applyLoad']) {
      expect(
        hasStatement(
          page.body(name, owner: state),
          '_scheduleInitialFullscreenIfNeeded();',
        ),
        isTrue,
        reason: '$name 就绪后应触发重进全屏',
      );
    }
  });

  test('重进全屏方法存在且一次性、由事件驱动', () {
    expect(
      hasStatement(
        page.body('_scheduleInitialFullscreenIfNeeded'),
        '_initialFullscreen.arm();',
      ),
      isTrue,
    );
    expect(
      hasStatement(
        page.body('_captureVideoControlsContext'),
        '_initialFullscreen.notify();',
      ),
      isTrue,
    );
    final IfStatement already = branch(attempt, 'isFullscreen(ctx)');
    final Statement hand = singleStatement(attempt, relinquish);
    expect(
      statementsMatching(already.thenStatement, relinquish),
      contains(same(hand)),
      reason: '调用点只在栈上已有全屏路由时放手，其余交给 push 内部',
    );
    final Statement open = singleStatement(
      attempt,
      'unawaited(_pushNeutralizedVideoFullscreen(ctx));',
    );
    expect(open.offset, greaterThan(already.end));
    expect(
      callsNamed(attempt, '_pushNeutralizedVideoFullscreen'),
      hasLength(1),
    );
  });

  test('新页认领 / 释放接管来的原生全屏（BUG-2043）', () {
    final FunctionBody init = page.body('initState', owner: state);
    expect(hasStatement(init, '_claimHandedOverNativeFullscreen();'), isTrue);
    expect(
      hasStatement(
        page.body('_claimHandedOverNativeFullscreen'),
        'FushiDesktopTitleBar.setContentFullscreen(owner: this, enabled: true);',
      ),
      isTrue,
    );
    expect(
      hasAssignment(
        init,
        '_handedOverFullscreenRelease',
        'onTeardown(_releaseHandedOverNativeFullscreen)',
      ),
      isTrue,
    );
    final AssignmentExpression titleRelease =
        nodesOf<AssignmentExpression>(init).singleWhere(
          (AssignmentExpression assignment) =>
              assignment.leftHandSide.toSource() == '_contentFullscreenRelease',
        );
    expect(
      hasStatement(
        titleRelease.rightHandSide,
        'FushiDesktopTitleBar.setContentFullscreen(owner: this, enabled: false);',
      ),
      isTrue,
    );

    // 先恢复原生全屏，再释放标题栏 owner 和控制器。
    final FunctionBody dispose = page.body('dispose', owner: state);
    final Statement release = singleStatement(
      dispose,
      '_handedOverFullscreenRelease.release();',
    );
    for (final String later in <String>[
      '_contentFullscreenRelease.release();',
      '_controller?.dispose();',
    ]) {
      expect(singleStatement(dispose, later).offset, greaterThan(release.end));
    }
    final IfStatement failed = branch(attempt, '_failed || _missingResource');
    final Block giveUp = failed.thenStatement as Block;
    expect(
      giveUp.statements.first.toSource(),
      '_releaseHandedOverNativeFullscreen();',
    );

    // push 有提前返回。只有路由建好后才能翻假，翻假和路由赋值必须是相邻语句。
    final FunctionBody route = page.body('_pushNeutralizedVideoFullscreen');
    final Statement hand = singleStatement(route, relinquish);
    expect(
      statementsAfter(hand).first,
      same(singleStatement(route, '_videoFullscreenRoute = fullscreenRoute;')),
    );
    final FunctionBody exit = page.body('_releaseHandedOverNativeFullscreen');
    final Statement guard = singleStatement(
      exit,
      'if (!_ownsHandedOverNativeFullscreen) return;',
    );
    expect(
      singleStatement(exit, 'unawaited(_exitVideoNativeFullscreen());').offset,
      greaterThan(guard.end),
    );
  });
}
