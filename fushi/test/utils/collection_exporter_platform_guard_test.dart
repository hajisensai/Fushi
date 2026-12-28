import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

/// TODO-829 平台分流守卫。
///
/// 硬约束：桌面（含 Linux）严格走 [FilePicker.saveFile]，移动端才用
/// [FushiShare.shareFiles]。Linux 无 share_plus 注册，桌面分支误调 Share 会崩。本守卫
/// 锁定 `collection_exporter.dart` 里 `Share.` 调用只出现在 `else`（非桌面）分支，
/// `FilePicker.platform.saveFile` 只出现在 `if (_isDesktop)` 分支——回归把它们移出
/// 各自分支即报红。
import '../helpers/dart_decl_ast.dart';

void main() {
  test('FushiShare.shareFiles is only reached in the non-desktop branch', () {
    final DartSource source = DartSource.file(
      'lib/src/utils/misc/collection_exporter.dart',
    );
    expect(
      source.declarationCode('_isDesktop'),
      contains('bool get _isDesktop =>'),
    );
    final FunctionBody body = source.body('saveOrShareExport');
    final IfStatement branch = nodesOf<IfStatement>(body).singleWhere(
      (IfStatement stmt) => stmt.expression.toSource() == '_isDesktop',
    );
    final String desktopBody = source.code(branch.thenStatement);
    final String mobileBody = source.code(branch.elseStatement!);
    expect(
      callsNamed(body, 'shareFiles'),
      everyElement(isIn(callsNamed(branch.elseStatement!, 'shareFiles'))),
    );

    expect(
      desktopBody,
      contains('FilePicker.platform.saveFile'),
      reason: '桌面分支必须走 FilePicker.saveFile',
    );
    expect(
      desktopBody,
      isNot(contains('Share.')),
      reason: '桌面分支绝不能调 Share.（Linux 无 share_plus 注册会崩）',
    );

    expect(
      mobileBody,
      contains('FushiShare.shareFiles'),
      reason: '移动分支才用 FushiShare.shareFiles',
    );
  });
}
