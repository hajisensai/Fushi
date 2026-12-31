import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

/// 源码守卫：侧栏打开时点面板不触发全屏/暂停（BUG-246 / TODO-275）。
///
/// 根因：侧栏 overlay 是视频 controls Stack 的子节点，但外层 [Listener] 用
/// `HitTestBehavior.translucent`，落在面板上的 pointer-up 仍冒泡进 [_handleVideoPointerUp]，
/// 其双击判定（400ms/48px）把「连续两次点面板」误判成「双击画面」→ 桌面全屏/移动暂停。
/// 修复在 [_handleVideoPointerUp] 顶部（`_pokeLockButton()` 之后、双击判定之前）加早返回：
/// 任意侧栏开着（`_videoSidePanel.value != null`）时一律不参与 toggle / 双击 / 暂停 / 全屏，
/// 并清掉双击追踪。
///
/// media_kit controls + 全屏路由跑不了 headless，故锁源码结构不变量。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  final MethodDeclaration handler =
      page.declaration('_handleVideoPointerUp', owner: '_VideoFushiPageState')
          as MethodDeclaration;
  final Block block = (handler.body as BlockFunctionBody).block;
  final IfStatement gate = block.statements
      .whereType<IfStatement>()
      .singleWhere(
        (IfStatement s) =>
            s.expression.toSource() == '_videoSidePanel.value != null',
      );

  test('侧栏打开时早返回门控存在且清双击追踪', () {
    expect(handler.returnType?.toSource(), 'void');
    expect(
      handler.parameters?.parameters.single.toSource(),
      'PointerUpEvent event',
    );
    final List<Statement> branch = (gate.thenStatement as Block).statements;
    expect(
      branch.map((Statement s) => s.toSource()),
      containsAllInOrder(<String>[
        '_lastVideoPointerUpAt = null;',
        '_lastVideoPointerUpPosition = null;',
        'return;',
      ]),
    );
  });

  test('门控排在 _pokeLockButton 之后、双击/全屏判定之前', () {
    final Statement poke = singleStatement(block, '_pokeLockButton();');
    final BinaryExpression interval = nodesOf<BinaryExpression>(block)
        .singleWhere(
          (BinaryExpression e) =>
              e.operator.lexeme == '>' &&
              e.rightOperand.toSource() == '_videoDoubleClickInterval',
        );
    final Expression fullscreen = callsNamed(
      block,
      '_toggleVideoFullscreen',
    ).single;
    expect(fullscreen.toSource(), '_toggleVideoFullscreen(controlsContext)');
    expect(poke.end, lessThan(gate.offset));
    expect(interval.offset, greaterThan(gate.end));
    expect(fullscreen.offset, greaterThan(gate.end));
  });
}
