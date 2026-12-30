// 守卫：网页小说书的新建 / 就地重建不在 UI isolate 上读盘、打 ZIP（#3722 c40 遗留）。
//
// 以前 `WebNovelLibrary.save` / `ensureTrailingPlaceholder` 在调用方 isolate 上逐章
// 同步读旧解压树（`readLnReaderLoadedChapter`）、再同步 `LnReaderEpubAssembler.build`
// 打包，长连载追一章界面就停一下。现在两者都经 `buildWebNovelEpubInBackground`
// （一次性后台 isolate）；组装结果的正确性由 web_novel_library_test 走真实入口钉着。
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../../../helpers/dart_decl_ast.dart';

void main() {
  final DartSource source = DartSource.library(
    'lib/src/media/novel/web/web_novel_library.dart',
  );
  final AstNode libraryClass = source.typeDeclaration('WebNovelLibrary');
  final calls = nodesOf<MethodInvocation>(libraryClass);

  test('WebNovelLibrary 里没有同步读旧章 / 同步打包', () {
    expect(callsNamed(libraryClass, 'readLnReaderLoadedChapter'), isEmpty);
    expect(
      calls.where(
        (call) =>
            call.realTarget?.toSource() == 'LnReaderEpubAssembler' &&
            call.methodName.name == 'build',
      ),
      isEmpty,
    );
  });

  test('新建 / 并章 / 补占位都走后台组装', () {
    expect(
      calls.where(
        (call) =>
            call.methodName.name == 'buildWebNovelEpubInBackground' &&
            call.realTarget == null &&
            call.parent is AwaitExpression,
      ),
      hasLength(3),
      reason: 'save 的并进已有书 / 新建书与 ensureTrailingPlaceholder 各一处',
    );
    expect(
      nodesOf<MethodInvocation>(
        source.body('buildWebNovelEpubInBackground'),
      ).any(
        (call) =>
            call.methodName.name == 'runIsolateWithRoots' &&
            call.typeArguments?.toSource() == '<Uint8List>',
      ),
      isTrue,
    );
  });
}
