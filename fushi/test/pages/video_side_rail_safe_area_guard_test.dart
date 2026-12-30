import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// 源码守卫（TODO-658/BUG-383）：视频左 / 右浮动侧栏在圆角 / 刘海手机上**不得**把系统
/// 安全区（cutout）与控件自有 margin **相加**双重内缩，否则按钮被推离侧边、形成对称大
/// 留白。
///
/// 背景：Android `styles.xml` 设 `windowLayoutInDisplayCutoutMode=shortEdges`，画面画进
/// 圆角 / 刘海区 → Flutter 报 `viewPadding.left/right` 非零。旧实现 `SafeArea`（按
/// viewPadding 内缩四边）**外套** `Padding(left/right:12)` 的控件自有 margin = 两段相加。
/// 修复=逐边取 `max(控件 margin, 系统安全区)`：既不被圆角裁掉（≥ 安全区），又不在安全区
/// 已够大时再叠 12（结果 = max，不再额外加）。
///
/// 用静态扫描守卫：真实 [MaterialVideoControls] + 多种 cutout 几何在 widget 测试里难稳定
/// 复现（依赖 host 平台 / VideoController / 真实 MediaQuery.viewPadding），故钉死 rail 内缩
/// 的合并方式与「不再用 SafeArea 外套 Padding」的源码不变量。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  final FunctionBody rail = page.body('_buildVideoSideRailFor');

  test('浮动侧栏不再用 SafeArea 外套控件 margin（避免双重内缩）', () {
    expect(callsNamed(rail, 'SafeArea'), isEmpty);
  });

  test('浮动侧栏内缩走 _mergeRailSafeAreaPadding（逐边取 max）', () {
    expect(
      callsNamed(
        rail,
        'Padding',
      ).map((Expression call) => namedArgumentOf(call, 'padding')?.toSource()),
      contains('_mergeRailSafeAreaPadding(padding)'),
    );
  });

  test('_mergeRailSafeAreaPadding 逐边对系统安全区取 max', () {
    final FunctionBody helper = page.body('_mergeRailSafeAreaPadding');
    expect(
      variableInitializerIn(helper, 'safe').toSource(),
      'MediaQuery.of(context).viewPadding',
    );
    final MethodInvocation call =
        nodesOf<ReturnStatement>(helper).single.expression! as MethodInvocation;
    expect(receiverOf(call)?.toSource(), 'EdgeInsets');
    expect(call.methodName.name, 'fromLTRB');
    expect(
      call.argumentList.arguments.map((Argument e) => e.toSource()),
      <String>[
        for (final String side in <String>['left', 'top', 'right', 'bottom'])
          'math.max(margin.$side, safe.$side)',
      ],
    );
  });
}
