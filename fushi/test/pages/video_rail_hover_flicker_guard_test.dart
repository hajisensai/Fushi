import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// 源码守卫（BUG-284）：视频右 / 左浮动学习按钮 rail 在鼠标 hover 时不闪烁。
///
/// 根因：rail 按钮是 opaque [IconButton]，叠在 media_kit 桌面控制条那个全画面
/// hover-tracking [MouseRegion] 之上。鼠标移到 rail 按钮上 → media_kit 的
/// `MouseRegion.onExit` 立即把 `visible` 置 false → [_videoControlsVisible] 派生 false →
/// rail [SizedBox.shrink] 消失 → 鼠标位置下方重新是 media_kit region → onEnter 把
/// visible 拉回 true → rail 重现 → 鼠标又落按钮上 → 每帧级别快速闪烁。
///
/// 修复（消除特殊情况）：rail 显隐判据 = `_videoControlsVisible || 鼠标悬在 rail 上`，并在
/// 按钮列上挂 `MouseRegion(opaque:false)` keep-alive（进 rail 置 _railHovered=true +
/// _pokeControlsVisible 续命；出 rail 置 false）。media_kit controls 跑不了 headless，故锁
/// 源码结构不变量。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  const String owner = '_VideoFushiPageState';

  test('存在 rail hover 单一真相源 _railHovered（ValueNotifier）并在 dispose 释放', () {
    final VariableDeclaration field =
        page.declaration('_railHovered', owner: owner, kind: DeclKind.field)
            as VariableDeclaration;
    final VariableDeclarationList fields =
        field.parent! as VariableDeclarationList;
    expect(fields.isFinal, isTrue);
    expect(fields.type?.toSource(), 'ValueNotifier<bool>');
    expect(
      hasStatement(
        page.body('dispose', owner: owner),
        '_railHovered.dispose();',
      ),
      isTrue,
    );
  });

  test('rail 显隐判据含「控制条可见 OR 鼠标悬在 rail 上」（hover 期间不被收走）', () {
    final FunctionBody rail = page.body('_buildVideoSideActionRail');
    final Expression builder = callsNamed(rail, 'ListenableBuilder').single;
    final Expression listenable = namedArgumentOf(builder, 'listenable')!;
    expect(listenable, isA<MethodInvocation>());
    final MethodInvocation merge = listenable as MethodInvocation;
    expect(chainReceiverOf(merge)?.toSource(), 'Listenable');
    expect(merge.methodName.name, 'merge');
    final ListLiteral sources =
        merge.argumentList.arguments.single.argumentExpression as ListLiteral;
    expect(sources.typeArguments?.toSource(), '<Listenable>');
    expect(
      sources.elements.map((CollectionElement element) => element.toSource()),
      containsAll(<String>['_videoControlsVisible', '_railHovered']),
    );
    final Expression build = namedArgumentOf(builder, 'builder')!;
    expect(
      nodesOf<IfStatement>(build).any(
        (IfStatement branch) =>
            sameCode(
              branch.expression.toSource(),
              '!controlsVisible && !railHovered',
            ) &&
            sameCode(
              branch.thenStatement.toSource(),
              'return const SizedBox.shrink();',
            ),
      ),
      isTrue,
      reason: '只在控制条不可见且鼠标未悬停时收走 rail（BUG-284）',
    );
  });

  test('rail 按钮列挂 keep-alive MouseRegion（opaque:false + 进 rail 续命）', () {
    final Expression region = callsNamed(
      page.body('_railHoverKeepAlive'),
      'MouseRegion',
    ).single;
    expect(namedArgumentOf(region, 'opaque')?.toSource(), 'false');
    for (final String event in <String>['onEnter', 'onHover']) {
      final Expression callback = namedArgumentOf(region, event)!;
      expect(
        hasAssignment(callback, '_railHovered.value', 'true'),
        isTrue,
        reason: event,
      );
      expect(
        hasStatement(callback, '_pokeControlsVisible();'),
        isTrue,
        reason: event,
      );
    }
    expect(
      hasAssignment(
        namedArgumentOf(region, 'onExit')!,
        '_railHovered.value',
        'false',
      ),
      isTrue,
    );
  });

  test('hover keep-alive 真正包住按钮列（不是整片 Positioned.fill）', () {
    final FunctionBody rail = page.body('_buildVideoSideRailFor');
    final Expression keepAlive = callsNamed(rail, '_railHoverKeepAlive').single;
    expect(
      namedArgumentOf(keepAlive, 'child'),
      same(callsNamed(rail, 'Column').single),
    );
  });

  test('字幕盒 hover 唤回光标 + 续命控制条（_handleSubtitleHover，BUG-284）', () {
    final MethodDeclaration handler =
        page.declaration('_handleSubtitleHover') as MethodDeclaration;
    expect(handler.returnType?.toSource(), 'void');
    expect(handler.parameters?.toSource(), '(bool hovering)');
    expect(hasStatement(handler.body, '_setCursorHidden(false);'), isTrue);
    expect(hasStatement(handler.body, '_pokeControlsVisible();'), isTrue);
    final Expression overlay = callsNamed(
      page.body('_buildVideoControlsInner'),
      'VideoSubtitleOverlay',
    ).single;
    expect(
      namedArgumentOf(overlay, 'onHoverChanged')?.toSource(),
      '_handleSubtitleHover',
    );
  });
}
