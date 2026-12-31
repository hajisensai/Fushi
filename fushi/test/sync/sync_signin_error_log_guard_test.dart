import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';
import 'sync_settings_schema_source_corpus.dart';

/// TODO-045 (observability): a failed Google sign-in only showed a transient
/// snackbar — the real cause (invalid_client 401, redirect mismatch, a blocked
/// connection) vanished. The sign-in handler must persist the full diagnostic
/// to ErrorLogService so it survives on the error-log page. This source guard
/// fails if either catch arm of `_signIn` stops logging.
///
/// TODO-585: `_signIn` 现住在 sync_settings_schema/account.part.dart；读合并语料
/// 而不是单文件，搬到哪个 part 都扫得到。
void main() {
  test('_signIn logs both catch arms to ErrorLogService', () {
    final FunctionBody signIn = DartSource.files(
      syncSettingsSchemaFiles(),
    ).body('_signIn');
    final List<CatchClause> arms = nodesOf<CatchClause>(signIn);
    expect(
      arms.map((CatchClause arm) => arm.exceptionType?.toSource()),
      containsAll(<String?>['SyncAuthError', null]),
    );
    for (final CatchClause arm in arms) {
      expect(
        hasStatement(
          arm.body,
          "ErrorLogService.instance.log('SyncSettings.signIn', e, st);",
        ),
        isTrue,
        reason: '每个登录异常分支都要记录错误和堆栈',
      );
    }
  });
}
