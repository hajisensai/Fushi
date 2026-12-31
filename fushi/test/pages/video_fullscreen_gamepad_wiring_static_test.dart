import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-697（TODO-1378）：视频全屏路由内手柄只有 B 可用、A/D-pad 静默 no-op 的
/// **页面接线**源码守卫。
///
/// 全屏是推到根 navigator 的独立路由，窗口侧 build() 外层的手柄输入层
/// _wrapVideoGamepadControls 不是这棵子树的祖先——修复 = 全屏路由 pageBuilder 的
/// 内容包进**同一个** wrapper，让两个表面共享一份手柄语义（不在 gamepad_service
/// 里加全屏特判）。真实页面无法 headless 加载（无 libmpv），机制本身由
/// video_fullscreen_gamepad_dispatch_test.dart 的同构 harness 行为测试覆盖；本文件
/// 锁死页面两处接线不被后续重构悄悄拆掉。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  const String state = '_VideoFushiPageState';

  Expression routeRoot() {
    final Expression builder = namedArgumentIn(
      page.body('_pushNeutralizedVideoFullscreen'),
      'pageBuilder',
    );
    final FunctionExpression callback = builder as FunctionExpression;
    expect(callback.parameters?.parameters, hasLength(3));
    return (callback.body as ExpressionFunctionBody).expression;
  }

  void expectGamepadHost(Expression root) {
    expect(
      callsNamed(root, 'WindowFullscreenHost'),
      contains(same(root)),
      reason: '视频页根必须登记为窗口全屏宿主',
    );
    final Expression child = namedArgumentOf(root, 'child')!;
    expect(
      callsNamed(child, '_wrapVideoGamepadControls'),
      contains(same(child)),
      reason: '手柄层必须直接挂在 WindowFullscreenHost 下，包住整页',
    );
  }

  test('全屏路由 pageBuilder 内容必须包进 _wrapVideoGamepadControls（BUG-697）', () {
    expectGamepadHost(routeRoot());
  });

  test('全屏路由自己登记为窗口全屏宿主（BUG-2913）', () {
    final Expression root = routeRoot();
    expect(
      callsNamed(root, 'WindowFullscreenHost'),
      contains(same(root)),
      reason: '视频全屏路由必须声明自己是窗口全屏宿主，否则任一宿主离场都会退掉全屏',
    );
  });

  test('窗口模式 build() 仍由 _wrapVideoGamepadControls 包住整页（两表面共享一份语义）', () {
    final BlockFunctionBody build =
        page.body('build', owner: state) as BlockFunctionBody;
    final ReturnStatement result =
        build.block.statements.last as ReturnStatement;
    expectGamepadHost(result.expression!);
    final FunctionBody wrapper = page.body(
      '_wrapVideoGamepadControls',
      owner: state,
    );
    final MapLiteralEntry action = nodesOf<MapLiteralEntry>(wrapper)
        .singleWhere(
          (MapLiteralEntry entry) =>
              entry.key.toSource() == 'GamepadButtonIntent',
        );
    final Expression invoke = namedArgumentOf(action.value, 'onInvoke')!;
    expect(
      countExpressions(invoke, '_handleVideoGamepadButton(intent.button)'),
      1,
    );
  });
}
