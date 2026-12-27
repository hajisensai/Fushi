import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

List<Statement> _statements(FunctionBody body) =>
    (body as BlockFunctionBody).block.statements;

void main() {
  // BUG-121：根 Overlay 的 entry 可能在页面 deactivate 后重建，LayoutBuilder
  // 还可能更晚才执行。两层都要在读取 appModel 或查找祖先前独立拦截。
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  const String owner = '_VideoFushiPageState';
  FunctionBody body(String name) => page.body(name, owner: owner);

  test('_overlayInert flag is set on deactivate and cleared on activate', () {
    final VariableDeclaration field =
        page.declaration('_overlayInert', owner: owner, kind: DeclKind.field)
            as VariableDeclaration;
    expect((field.parent as VariableDeclarationList).type?.toSource(), 'bool');

    Iterable<String> statements(String method) =>
        _statements(body(method)).map((Statement s) => s.toSource());

    expect(
      statements('deactivate'),
      containsAllInOrder(<String>[
        '_overlayInert = true;',
        'super.deactivate();',
      ]),
    );
    expect(
      statements('activate'),
      containsAllInOrder(<String>[
        'super.activate();',
        '_overlayInert = false;',
      ]),
    );
  });

  test(
    'popup overlay LayoutBuilder bails out during teardown before lookups',
    () {
      const String guard =
          'if (!mounted || _overlayInert) return const SizedBox.shrink();';
      final FunctionBody overlay = body('_buildPopupOverlay');
      expect(
        _statements(overlay).first.toSource(),
        guard,
        reason: '外层必须在读取 appModel 前空渲染',
      );

      final Expression layout = callsNamed(overlay, 'LayoutBuilder').single;
      final FunctionExpression builder =
          namedArgumentOf(layout, 'builder') as FunctionExpression;
      final List<Statement> inner = _statements(builder.body);
      expect(inner.first.toSource(), guard, reason: '布局阶段必须重新检查销毁标志');
      final VariableDeclarationList screen = inner
          .whereType<VariableDeclarationStatement>()
          .map((VariableDeclarationStatement s) => s.variables)
          .singleWhere(
            (VariableDeclarationList list) => list.variables.any(
              (VariableDeclaration v) => v.name.lexeme == 'screen',
            ),
          );
      expect(screen.keyword?.lexeme, 'final');
      expect(screen.type?.toSource(), 'Size');
      expect(screen.offset, greaterThan(inner.first.end));
    },
  );
}
