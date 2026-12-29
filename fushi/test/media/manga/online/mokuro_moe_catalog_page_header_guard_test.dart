import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';
import '../../../helpers/dart_decl_ast.dart';

String _navigationBranch(String source) {
  final DartSource page = DartSource(source);
  final IfStatement navigation = nodesOf<IfStatement>(page.unit).singleWhere(
    (IfStatement branch) =>
        branch.expression.toSource() == 'navigation != null',
  );
  return page.code(navigation.thenStatement);
}

bool _preservesSelectedSeriesIdentity(String branch) {
  return branch.contains('snapshot.seriesName') &&
      branch.contains('Text(') &&
      branch.contains('seriesName');
}

void main() {
  test('segmented catalog header keeps selected Mokuro series identity', () {
    final String source = File(
      'lib/src/media/manga/online/mokuro_moe_catalog_page.dart',
    ).readAsStringSync();
    final String branch = _navigationBranch(source);

    expect(branch, isNotEmpty);
    expect(
      _preservesSelectedSeriesIdentity(branch),
      isTrue,
      reason: '进入系列后，导航同行化不能丢掉 snapshot.seriesName',
    );

    final String mutant = branch.replaceFirst('snapshot.seriesName', 'null');
    expect(
      _preservesSelectedSeriesIdentity(mutant),
      isFalse,
      reason: '移除系列身份的 mutation 必须把守卫杀红',
    );
  });
}
