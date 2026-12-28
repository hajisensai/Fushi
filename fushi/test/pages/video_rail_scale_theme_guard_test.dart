import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 源码守卫（TODO-388 / TODO-604 / TODO-635）：屏幕左 / 右浮动 rail 按钮吃「界面大小」+「主题」，
/// 与其它控件一致。
///
/// 历史回归：rail 按钮硬编码 `Colors.black` 背景 + `Colors.white` 图标，且 [IconButton]
/// 不传 `iconSize` → 永远默认 24px、既不随 appUiScale 缩放也不随主题色变（与底栏 / 顶栏 /
/// 侧边锁按钮不一致）。修复后图标尺寸走 [_videoControlIconSize]（base × _videoUiScale），
/// 图标色固定取 chrome 中性亮前景，确保在暗画面上可读。
/// TODO-635：裸图标不再包半透明圆形 Material 背景。
void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );

  final FunctionBody rail = page.body('_buildVideoSideRailFor');
  Expression button() => callsNamed(rail, 'FushiIconButtonControl').single;

  test('rail 图标尺寸走 _videoControlIconSize（吃 appUiScale，不再默认 24px）', () {
    expect(
      namedArgumentOf(button(), 'iconSize')?.toSource(),
      '_videoControlIconSize',
    );
  });

  test('rail 裸图标走 chrome 固定亮色前景（不再硬编码黑白）', () {
    expect(
      namedArgumentOf(button(), 'color')?.toSource(),
      'videoChromeNeutralForeground',
    );
    expect(countExpressions(rail, 'Colors.black.withValues(alpha: 0.42)'), 0);
    expect(
      namedArgumentNodes(
        rail,
        'color',
      ).map((Expression value) => value.toSource()),
      isNot(contains('Colors.white')),
    );
  });

  test('TODO-635：rail 按钮无 surface@0.55 圆形 Material 背景', () {
    expect(countExpressions(rail, 'cs.surface.withValues(alpha: 0.55)'), 0);
    expect(callsNamed(rail, 'CircleBorder'), isEmpty);
  });
}
