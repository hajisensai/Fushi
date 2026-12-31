import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  test('media item edit dialog uses shared MD3 dialog chrome and tokens', () {
    final DartSource page = DartSource.library(
      'lib/src/pages/implementations/media_item_edit_dialog_page.dart',
    );
    const String owner = 'MediaItemEditDialogFrame';
    final FunctionBody build = page.body('build', owner: owner);
    expect(countExpressions(build, 'FushiDesignTokens.of(context)'), 1);
    final Expression frame = callsNamed(build, 'FushiDialogFrame').single;
    expect(
      namedArgumentOf(frame, 'child'),
      same(callsNamed(build, 'FushiModalSheetFrame').single),
    );
    final Expression padding = namedArgumentOf(frame, 'insetPadding')!;
    expect(
      sameCode(
        padding.toSource(),
        'EdgeInsets.symmetric(horizontal: tokens.spacing.card, vertical: tokens.spacing.gap)',
      ),
      isTrue,
    );
    final AstNode dialog = page.typeDeclaration(owner);
    expect(callsNamed(dialog, 'adaptiveAlertDialog'), isEmpty);
    expect(
      countExpressions(
        dialog,
        'const EdgeInsets.symmetric(horizontal: 16, vertical: 12)',
      ),
      0,
    );
  });
}
