import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 源码守卫：视频侧栏面板的关闭模型（BUG-254 / TODO-303 / TODO-637）。
///
/// ① overlay 面板 `_buildVideoSidePanelOverlay`（倍速/设置/收藏句子等）在面板后面铺一层
///    全屏不可见 barrier（`GestureDetector(behavior: HitTestBehavior.opaque, onTap:
///    _hideVideoSidePanel)`），点面板外只关面板、不冒泡到控制条 Listener；该面板 widget
///    `VideoTranslucentSidePanel` 不渲染右上角 `Icons.close`（BUG-254，保持现状）。
/// ② TODO-637：字幕列表 `VideoSubtitleJumpPanel` 改回「带 × 的非阻塞侧栏」——画面区不再叠
///    barrier（它会吃掉画面字幕查词手势，TODO-636），头部带回 `Icons.close` X 关闭按钮。
///
/// media_kit 渲染跑不了 headless，故锁源码结构不变量（overlay barrier 存在 + overlay 面板无
/// X；字幕列表有 X）。
void main() {
  test('点外关闭的全屏 barrier 位于面板内容下方', () {
    final DartSource page = DartSource.library(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    final FunctionBody overlay = page.body('_buildVideoSidePanelOverlay');
    final Expression content = variableInitializerIn(overlay, 'panelContent');
    expect(callsNamed(content, '_buildVideoSidePanelContent'), hasLength(1));
    expect(
      page.declaration('_buildVideoSidePanelContent'),
      isA<MethodDeclaration>(),
    );

    final Expression stack = callsNamed(overlay, 'Stack').single;
    expect(namedArgumentOf(stack, 'fit')?.toSource(), 'StackFit.expand');
    final ListLiteral children =
        namedArgumentOf(stack, 'children') as ListLiteral;
    final Expression barrier = callsNamed(children, 'GestureDetector').single;
    expect(
      children.elements,
      containsAllInOrder(<CollectionElement>[
        barrier,
        children.elements.singleWhere(
          (CollectionElement e) => e.toSource() == 'panelContent',
        ),
      ]),
    );
    expect(
      namedArgumentOf(barrier, 'behavior')?.toSource(),
      'HitTestBehavior.opaque',
    );
    expect(
      namedArgumentOf(barrier, 'onTap')?.toSource(),
      '_hideVideoSidePanel',
      reason: '同一个遮罩必须无条件关闭侧栏',
    );
  });

  test('普通侧栏不渲染关闭按钮', () {
    final DartSource panel = DartSource.file(
      'lib/src/media/video/video_side_panel.dart',
    );
    final Iterable<String> icons = nodesOf<PrefixedIdentifier>(
      panel.units.single,
    ).map((PrefixedIdentifier id) => id.toSource());
    expect(icons, isNot(contains('Icons.close')));
    expect(icons, isNot(contains('FushiIcons.close')));
  });

  test('字幕列表两处关闭按钮都将关闭图标与 onClose 绑定在一起', () {
    final DartSource panel = DartSource.file(
      'lib/src/media/video/video_subtitle_jump_panel.dart',
    );
    final Iterable<Expression> buttons =
        callsNamed(panel.units.single, 'FushiIconButtonControl').where(
          (Expression button) =>
              namedArgumentOf(button, 'onPressed')?.toSource() ==
              'widget.onClose',
        );
    expect(buttons, hasLength(2));
    for (final Expression button in buttons) {
      final Expression icon = namedArgumentOf(button, 'icon')!;
      expect(
        nodesOf<PrefixedIdentifier>(
          icon,
        ).map((PrefixedIdentifier id) => id.toSource()),
        contains('FushiIcons.close'),
      );
    }
  });
}
