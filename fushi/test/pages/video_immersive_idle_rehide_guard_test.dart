import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import 'video_fushi_page_source_corpus.dart';

/// 源码守卫（BUG-923）：沉浸模式下鼠标光标 + 沉浸退出按钮**静止超时**也要隐藏。
///
/// 根因：沉浸态 media_kit 控制条被 IgnorePointer + 门控整体关掉、其 visibilityNotifier
/// 不再翻 → [_applyControlsVisibilityFromMediaKit]（OS 光标隐藏唯一权威）只在进沉浸那一刻
/// 跑一次；真实鼠标移动 [_setCursorHidden]`(false)` 唤回光标后，[_pokeLockButton] 的 2s 定时器
/// **只清 [_lockButtonVisible]**，既不重隐光标、也不释放 hover 保活 [_lockButtonHovered]
/// （keep-alive 顶住 `_lockButtonVisible || _lockButtonHovered` → 按钮永不淡出）。用户报
/// 「沉浸模式鼠标和沉浸按钮都不会隐藏，除非把鼠标移到别处」。
///
/// 修复：[_pokeLockButton] 定时器回调补「空闲重隐」——桌面重跑 [_applyControlsVisibilityFromMediaKit]
/// 按门控 / overlay 重隐光标；光标真被隐藏时（[_cursorHidden]）再释放 [_lockButtonHovered]，
/// 让按钮随光标同步淡出（光标仍可见时不清 hover，保 BUG-294）。media_kit controls 跑不了
/// headless，故锁源码结构不变量（与 [video_immersive_cursor_hide_guard_test] 同理）。
void main() {
  final FunctionBody poke = DartSource.file(
    '$kVideoFushiPartDir/controls_visibility.part.dart',
  ).body('_pokeLockButton');
  final MethodInvocation timer =
      callsNamed(poke, 'Timer').single as MethodInvocation;
  final FunctionBody callback =
      (timer.argumentList.arguments.last as FunctionExpression).body;
  final IfStatement desktop = nodesOf<IfStatement>(callback).singleWhere(
    (IfStatement branch) =>
        branch.expression.toSource() == '_isDesktopVideoControls',
  );
  test('静止超时先清锁按钮可见性，再在桌面重跑光标策略', () {
    final AssignmentExpression assignment =
        timer.parent! as AssignmentExpression;
    expect(assignment.leftHandSide.toSource(), '_lockButtonHideTimer');
    final Statement fade = singleStatement(
      callback,
      '_lockButtonVisible.value = false;',
    );
    expect(fade.parent, same(desktop.parent));
    expect(fade.end, lessThan(desktop.offset));
    singleStatement(
      desktop.thenStatement,
      '_applyControlsVisibilityFromMediaKit();',
    );
  });
  test('桌面光标策略执行后才根据隐藏状态释放 hover', () {
    final Statement refresh = singleStatement(
      desktop.thenStatement,
      '_applyControlsVisibilityFromMediaKit();',
    );
    final Statement release = singleStatement(
      desktop.thenStatement,
      'if (_cursorHidden.value) _lockButtonHovered.value = false;',
    );
    expect(release.parent, same(refresh.parent));
    expect(release.offset, greaterThan(refresh.end));
  });
  test('BUG-294：不得有额外的无条件 hover 清零', () {
    expect(countExpressions(poke, '_lockButtonHovered.value = false'), 1);
  });
}
