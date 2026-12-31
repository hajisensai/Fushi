import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../../../helpers/dart_decl_ast.dart';

bool _preservesSelectedSeriesIdentity(AstNode branch) {
  final Expression name = variableInitializerIn(branch, 'seriesName');
  return sameCode(name.toSource(), 'snapshot.seriesName') &&
      nodesOf<MethodInvocation>(branch).any(
        (call) =>
            call.methodName.name == 'Text' &&
            call.argumentList.arguments.firstOrNull?.toSource() == 'seriesName',
      );
}

void main() {
  test('segmented catalog header keeps selected Mokuro series identity', () {
    final DartSource source = DartSource.library(
      'lib/src/media/manga/online/mokuro_moe_catalog_page.dart',
    );
    final FunctionBody build = source.body(
      'build',
      owner: '_MokuroMoeCatalogPageState',
    );
    final branches = nodesOf<IfStatement>(build).where(
      (stmt) => sameCode(stmt.expression.toSource(), 'navigation != null'),
    );
    expect(branches, hasLength(1));
    final Statement branch = branches.single.thenStatement;
    expect(
      _preservesSelectedSeriesIdentity(branch),
      isTrue,
      reason: '进入系列后，导航同行化不能丢掉 snapshot.seriesName',
    );

    final String mutant = branch.toSource().replaceFirst(
      'snapshot.seriesName',
      'null',
    );
    expect(
      _preservesSelectedSeriesIdentity(
        DartSource('void header() $mutant').body('header'),
      ),
      isFalse,
      reason: '移除系列身份的 mutation 必须把守卫杀红',
    );
  });
}
