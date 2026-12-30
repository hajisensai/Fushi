import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

Iterable<String> _conditions(Expression e) sync* {
  if (e is BinaryExpression && e.operator.lexeme == '||') {
    yield* _conditions(e.leftOperand);
    yield* _conditions(e.rightOperand);
  } else {
    yield e.toSource();
  }
}

/// 源码守卫：视频**真 overlay 侧栏**（设置 / 音轨 / 倍速 / 收藏句 / 字幕源，经
/// `_videoSidePanel`）打开时，背景的 media_kit 控制条与右侧操作 rail 不再冒出来盖在面板
/// 后面（BUG-253 / TODO-300）。
///
/// 根因：控制条显隐镜像 `_videoControlsVisible` 与 media_kit 自己的控制条此前只被
/// `_immersiveLocked` 抑制、从不看 `_videoSidePanel`。修复把「面板开则抑制」扩展到
/// 控制条显隐 / hover / rail 可见性 / media_kit 指针全部路径，与沉浸锁同源门控。
///
/// BUG-371：字幕跳转列表（`_subtitleListVisible`）是 **push-aside** 侧栏
/// （`_videoWithSubtitlePanel` 的 `Row[Expanded(video), 面板列]`，TODO-314），把画面挤窄到
/// 左侧、**不遮挡**叠在画面上的控制条 / rail。故它**不应**再纳入这些抑制门控——开字幕列表时
/// 左右控制按钮应继续可见可用（用户：「字幕列表只是侧边栏，左边的按钮应该还可以换出」）。
/// 本守卫据此反向断言：抑制门控里**只有** `_videoSidePanel`（+ 沉浸锁 / 编辑态），
/// **没有** `_subtitleListVisible`。
///
/// media_kit controls + hover 时序跑不了 headless，故锁源码结构不变量（与既有
/// video_mouse_autohide_guard_test / video_settings_panel_no_fullscreen_guard_test 同范式）。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  const Map<String, String> gates = <String, String>{
    '_immersiveLocked': '_immersiveLocked.value',
    '_videoSidePanel': '_videoSidePanel.value != null',
    '_episodeListVisible': '_episodeListVisible.value',
    '_videoControlEditMode': '_videoControlEditMode.value',
  };

  Expression getter(String name) =>
      (page.body(name) as ExpressionFunctionBody).expression;

  test('控制条显隐由遮挡状态和 media_kit 可见性共同决定', () {
    final FunctionBody body = page.body('_applyControlsVisibilityFromMediaKit');
    final Expression gated = variableInitializerIn(body, 'gated');
    final VariableDeclarationList declaration = gated
        .thisOrAncestorOfType<VariableDeclarationList>()!;
    expect(declaration.isFinal, isTrue);
    expect(declaration.type?.toSource(), 'bool');
    expect(_conditions(gated), unorderedEquals(gates.values));
    expect(
      nodesOf<SimpleIdentifier>(body).map((SimpleIdentifier id) => id.name),
      isNot(contains('_subtitleListVisible')),
    );
    expect(
      variableInitializerIn(body, 'visible').toSource(),
      '!gated && _mediaKitControlsVisible.value',
    );
    singleStatement(body, '_videoControlsVisible.value = visible;');
  });

  test('右侧操作栏保留沉浸锁和悬停分支，字幕列表不强制隐藏操作栏', () {
    expect(
      _conditions(getter('_videoSideActionRailStronglySuppressed')),
      unorderedEquals(<String>[
        '_videoSidePanel.value != null',
        '_videoControlEditMode.value',
      ]),
    );
    final List<IfStatement> branches = nodesOf<IfStatement>(
      page.body('_buildVideoSideActionRail'),
    );
    final IfStatement hidden = branches.singleWhere(
      (IfStatement s) =>
          s.expression.toSource() == '!controlsVisible && !railHovered',
    );
    expect(hidden.thenStatement.toSource(), 'return const SizedBox.shrink();');
    expect(
      branches.any(
        (IfStatement s) => s.expression.toSource() == '_immersiveLocked.value',
      ),
      isTrue,
    );
  });

  test('media_kit 控制条的指针拦截条件与监听对象一致，排除字幕列表', () {
    final FunctionBody body = page.body('_buildVideoControlsInner');
    final Expression pointer = callsNamed(body, 'IgnorePointer').singleWhere(
      (Expression call) =>
          namedArgumentOf(call, 'child')?.toSource() ==
          'AdaptiveVideoControls(state)',
    );
    expect(
      namedArgumentOf(pointer, 'ignoring')?.toSource(),
      '_videoControlsIgnorePointers',
    );
    expect(
      _conditions(getter('_videoControlsIgnorePointers')),
      unorderedEquals(gates.values),
    );

    // 外层主题也监听字幕列表，只核对直接构建 IgnorePointer 的那层。
    final Expression builder = callsNamed(body, 'ListenableBuilder')
        .singleWhere((Expression call) {
          final Expression? callback = namedArgumentOf(call, 'builder');
          return callback is FunctionExpression &&
              callback.body is ExpressionFunctionBody &&
              identical(
                (callback.body as ExpressionFunctionBody).expression,
                pointer,
              );
        });
    final Expression listenable = namedArgumentOf(builder, 'listenable')!;
    final ListLiteral inputs = nodesOf<ListLiteral>(listenable).single;
    expect(
      inputs.elements.map((CollectionElement item) => item.toSource()),
      unorderedEquals(gates.keys),
    );
  });

  test('打开面板收起控制条，关闭面板唤回控制条', () {
    final FunctionBody show = page.body('_showVideoSidePanel');
    expect(callsNamed(show, '_pokeControlsVisible'), isEmpty);
    singleStatement(show, '_markControlsVisible(false);');
    singleStatement(
      page.body('_hideVideoSidePanel'),
      '_pokeControlsVisible();',
    );
  });
}
