import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

/// TODO-829 桌面（含 Linux）只能保存文件，Linux 没有 share_plus 注册。
void main() {
  test('FushiShare.shareFiles is only reached in the non-desktop branch', () {
    final DartSource source = DartSource.file(
      'lib/src/utils/misc/collection_exporter.dart',
    );
    final FunctionDeclaration desktop =
        source.declaration('_isDesktop') as FunctionDeclaration;
    expect(desktop.isGetter, isTrue);
    expect(desktop.returnType?.toSource(), 'bool');
    expect(desktop.functionExpression.body, isA<ExpressionFunctionBody>());

    final FunctionBody body = source.body('saveOrShareExport');
    final IfStatement branch = nodesOf<IfStatement>(body).singleWhere(
      (IfStatement node) => node.expression.toSource() == '_isDesktop',
    );
    final Statement mobile = branch.elseStatement!;
    final Statement desktopBranch = branch.thenStatement;

    // 从整个函数收集，再核对所属分支，防止分支外又调用一次。
    final List<MethodInvocation> calls = nodesOf<MethodInvocation>(body);
    void requireIn(Statement scope, String receiver, String method) {
      final Iterable<MethodInvocation> matches = calls.where(
        (MethodInvocation call) =>
            call.methodName.name == method &&
            receiverOf(call)?.toSource() == receiver,
      );
      expect(matches, isNotEmpty, reason: '缺少 $receiver.$method');
      expect(
        nodesOf<MethodInvocation>(scope),
        containsAll(matches),
        reason: '$receiver.$method 必须在对应平台分支内',
      );
    }

    requireIn(desktopBranch, 'FilePicker.platform', 'saveFile');
    requireIn(mobile, 'FushiShare', 'shareFiles');
    expect(identifiersIn(desktopBranch), isNot(contains('Share')));
    expect(identifiersIn(desktopBranch), isNot(contains('FushiShare')));
  });
}
