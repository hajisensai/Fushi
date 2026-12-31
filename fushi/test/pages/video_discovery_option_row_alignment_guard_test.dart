import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// BUG-1765：资源/订阅面板的「默认受管视频来源 / 附带字幕」两个下拉并排，
/// 左侧带 helperText（BUG-1713 加的）而右侧没有，Row 居中对齐时右框被往下
/// 挤半个 helper 高度，两个输入框底边错位（用户 2026-08-21 截图）。
///
/// 2026-11 起落地选项改成同高的 M3E 菜单 chip（`_ResourceMenuSelect`），排在
/// 一个 `Wrap` 里；BUG-1713 要的说明进 tooltip，不再有 helperText。守卫钉死：
/// 来源选择挂在选项 Wrap 里，且这一段不再出现 helperText（高度差的来源）。
/// 用源码扫描而不是 widget 测试，因为该选项行埋在需要完整 registry/sources
/// 装配的 surface 深处。
void main() {
  test('来源/字幕选择是同高 chip，不再有 helperText 挤歪并排控件', () {
    final DartSource dialog = DartSource.file(
      'lib/src/pages/implementations/video_discovery_acquisition_dialogs.dart',
    );
    final FunctionBody options = dialog.body('_buildOptions');
    Expression chip(String key) =>
        callsNamed(options, '_ResourceMenuSelect').singleWhere(
          (Expression menu) => sameCode(
            namedArgumentOf(menu, 'key')?.toSource() ?? 'null',
            "const ValueKey<String>('$key')",
          ),
        );

    final Expression source = chip('video-resource-source');
    final Expression policy = chip('video-resource-subtitle-policy');
    // 本地来源受 if (!_remote) 控制，允许集合条件，不能隔着 Row。
    ListLiteral childrenOf(Expression menu) {
      AstNode item = menu;
      while (item.parent is IfElement) {
        item = item.parent!;
      }
      expect(item.parent, isA<ListLiteral>(), reason: '选项必须直接放在 children 中');
      return item.parent! as ListLiteral;
    }

    final ListLiteral children = childrenOf(source);
    expect(childrenOf(policy), same(children));
    expect(source.offset, lessThan(policy.offset));
    expect(
      callsNamed(options, 'Wrap').where(
        (Expression wrap) => namedArgumentOf(wrap, 'children') == children,
      ),
      hasLength(1),
      reason: '来源与字幕选择须共用一个 Wrap',
    );
    expect(
      namedArgumentNodes(children, 'helperText'),
      isEmpty,
      reason: '并排选项里带 helperText 会让控件高度不一、底边错位（BUG-1765）',
    );
  });
}
