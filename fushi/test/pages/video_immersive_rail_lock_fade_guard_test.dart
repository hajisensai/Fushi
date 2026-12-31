import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import 'video_fushi_page_source_corpus.dart';

/// 源码守卫（TODO-1287）：沉浸模式退出按钮「不会消失」的回归防护。
///
/// 根因：沉浸态（[_immersiveLocked]）下锁按钮曾有「固定左侧解锁钮」与「拖到侧栏的锁」
/// 两条渲染路径，后者缺 2s 自动淡出门控（[_lockButtonVisible] || [_lockButtonHovered]
/// 决定显隐 + AnimatedOpacity 淡入淡出 + IgnorePointer 淡出后不拦点击）→ 常驻可见，
/// 用户报「沉浸模式按钮不会消失」。
///
/// 修复：[_withImmersiveLockAutoHide] wrapper 统一门控。沉浸布局（2026-10-25）之后沉浸态
/// 只剩一条渲染路径——沉浸布局的左右两条侧栏（含锁按钮）整层包在这个 wrapper 里。
///
/// media_kit controls 跑不了 headless（rail / 锁按钮都需真 controller），故锁源码结构
/// 不变量（与 [video_lock_button_fade_parity_guard_test] /
/// [video_immersion_button_hover_guard_test] 同理）。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  const String wrapper = '_withImmersiveLockAutoHide';
  test('沉浸退出按钮自动淡出 wrapper 接收必需的 child', () {
    final MethodDeclaration method =
        page.declaration(wrapper) as MethodDeclaration;
    expect(method.returnType?.toSource(), 'Widget');
    expect(method.parameters?.toSource(), '({required Widget child})');
  });

  test('默认锁按钮和沉浸退出按钮共用淡出门控和 hover 保活', () {
    final FunctionBody body = page.body(wrapper);
    final Expression gate = callsNamed(body, 'FadingChromeGate').single;
    expect(namedArgumentOf(gate, 'visible')?.toSource(), 'visible');
    expect(
      sameCode(
        variableInitializerIn(body, 'visible').toSource(),
        '_lockButtonVisible.value || _lockButtonHovered.value',
      ),
      isTrue,
    );
    expect(
      namedArgumentOf(gate, 'duration')?.toSource(),
      '_videoControlsTransitionDuration',
    );
    expect(namedArgumentNodes(body, 'curve'), isEmpty);
    expect(
      sameCode(
        namedArgumentOf(gate, 'child')!.toSource(),
        '_lockButtonHoverKeepAlive(child: child)',
      ),
      isTrue,
    );
    expectFadingChromeGateContract();
  });

  test('沉浸分支把左右侧栏一起放进自动淡出层', () {
    final IfStatement locked =
        nodesOf<IfStatement>(
          page.body('_buildVideoSideActionRail'),
        ).singleWhere(
          (IfStatement branch) =>
              branch.expression.toSource() == '_immersiveLocked.value',
        );
    final Expression layer = callsNamed(locked.thenStatement, wrapper).single;
    final Expression child = namedArgumentOf(layer, 'child')!;
    final ForElement rails = nodesOf<ForElement>(child).singleWhere(
      (ForElement loop) =>
          countExpressions(loop.forLoopParts, 'VideoImmersiveSlot.railSlots') ==
          1,
    );
    final Expression rail = callsNamed(
      rails.body,
      '_buildVideoSideRailFor',
    ).single;
    expect(
      sameCode(
        namedArgumentOf(rail, 'items')!.toSource(),
        '_immersiveRailItems(immersive, side)',
      ),
      isTrue,
    );
  });
}
