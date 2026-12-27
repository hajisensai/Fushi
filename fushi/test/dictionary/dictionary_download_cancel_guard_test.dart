import 'package:analyzer/dart/ast/ast.dart'
    show
        CompilationUnit,
        Expression,
        FormalParameter,
        MethodDeclaration,
        MethodInvocation,
        SimpleIdentifier;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart' show receiverOf;
import '../helpers/dart_decl_ast.dart'
    show DartSource, DeclKind, namedArgumentOf, nodesOf;

List<MethodInvocation> _dictionaryDownloadCalls(DartSource ast) =>
    <MethodInvocation>[
      for (final CompilationUnit unit in ast.units)
        for (final MethodInvocation call in nodesOf<MethodInvocation>(unit))
          if (receiverOf(call) case SimpleIdentifier(
            name: 'DictionaryDownloader',
          ) when call.methodName.name == 'download')
            call,
    ];

/// BUG-1499 / BUG-1500 回归守卫。
///
/// 这四条守的是三个**结构性**事实，任何一条塌了都会把用户带回「只能干等」或者
/// 「取消把词典库毁了」：
/// 1. 每个 `DictionaryDownloader.download(` 调用点都得真传 `cancelToken:`——BUG-1499
///    的根因就是形参存在但三个调用点一个都不传，取消入口从来没接上过。
/// 2. 进度框的收尾不得再由发起方 `Navigator.pop(context)`——那一 pop 在用户已经把
///    进度框收起来之后会弹掉词典页本身，也正因为它，"隐藏" 以前根本不可能。
/// 3. 自动更新必须与手动下载共用同一把锁（`dictionaryDownloadController.run`）。
/// 4. 词典导入链路不得接受取消令牌：native 导入是一次不可分割的 FFI 调用，内部是
///    「导新到 temp → 删旧 → publish」，塞进任何中途取消检查点都可能停在「删旧
///    之后」，把用户已有的词典毁掉。
void main() {
  const String dialogPagePath =
      'lib/src/pages/implementations/dictionary_dialog_page.dart';
  const String appModelPath =
      'lib/src/models/dictionary_maintenance_service.dart';
  const String importManagerPath =
      'lib/src/models/dictionary_import_manager.dart';

  test('每个词典下载调用点都真的传了 cancelToken', () {
    for (final String path in <String>[dialogPagePath, appModelPath]) {
      final DartSource ast = DartSource.library(path);
      final List<MethodInvocation> calls = _dictionaryDownloadCalls(ast);
      expect(calls, isNotEmpty, reason: '$path 里找不到下载调用点，守卫锚点过期');
      for (final MethodInvocation call in calls) {
        final Expression? cancelToken = namedArgumentOf(call, 'cancelToken');
        expect(
          cancelToken,
          isNotNull,
          reason:
              '$path 的某个 DictionaryDownloader.download 没传 cancelToken：'
              '这正是 BUG-1499 的根因形态（形参在、没人传，取消按钮按了没用）\n'
              '${call.toSource()}',
        );
      }
    }
  });

  test('进度框的收尾不再由发起方 Navigator.pop（否则收起后会弹掉词典页）', () {
    final DartSource dialogAst = DartSource.library(dialogPagePath);
    final String runner = dialogAst.bodyCode(
      '_runWithDownloadProgressDialog',
      owner: '_DictionaryDialogPageState',
    );
    expect(
      runner.contains('Navigator.pop('),
      isFalse,
      reason:
          '任务收尾处再出现 Navigator.pop 就意味着：用户把进度框收起来之后，'
          '收尾那一 pop 会弹掉词典页本身。关闭必须由对话框自己（AutoCloser）负责。',
    );
    expect(
      dialogAst.typeCode('DictionaryDownloadProgressAutoCloser'),
      contains('class DictionaryDownloadProgressAutoCloser'),
      reason: '进度框的自动关闭必须由活在 dialog route 内的 AutoCloser 负责',
    );
  });

  test('静默自动更新与手动下载共用同一把锁', () {
    final DartSource appModelAst = DartSource.library(appModelPath);
    final String auto = appModelAst.bodyCode(
      'maybeAutoUpdateDictionaries',
      owner: 'DictionaryMaintenanceService',
    );
    expect(
      auto.contains('dictionaryDownloadController.run('),
      isTrue,
      reason:
          '自动更新不走同一把锁 → 它与手动下载能并发写同一本词典，'
          '而两边导入共用同一个 import_temp 暂存目录（BUG-1500）',
    );
    expect(
      auto.contains('isBusy: dictionaryDownloadController.isBusy'),
      isTrue,
      reason:
          '「是否已有下载在跑」的判据必须是 app 级 controller，'
          '不能退回本类私有的 bool（那挡不住词典页的手动下载）',
    );
  });

  test('词典导入链路不接受取消令牌（导入中途取消会毁掉已有词典）', () {
    final DartSource importAst = DartSource.library(importManagerPath);
    for (final String methodName in <String>[
      'importFromDirectory',
      'importFromFile',
    ]) {
      final MethodDeclaration decl =
          importAst.declaration(
                methodName,
                owner: 'DictionaryImportManager',
                kind: DeclKind.method,
              )
              as MethodDeclaration;
      final List<FormalParameter> params =
          decl.parameters?.parameters ?? const <FormalParameter>[];
      final bool hasCancelParam = params.any(
        (FormalParameter param) =>
            (param.name?.lexeme ?? '').toLowerCase().contains('cancel'),
      );
      expect(
        hasCancelParam,
        isFalse,
        reason:
            '$methodName 出现取消参数：native 导入是一次不可分割的 FFI 调用，'
            '而 Dart 侧「删旧 → publish」之间的任何中断都会让用户旧词典已删、'
            '新词典没落地。要支持真取消必须先让 C++ 侧有安全检查点（BUG-1499）。',
      );
    }
  });

  test('AST 调用匹配器本身有效（守卫的自校验）', () {
    const String sample = '''
// DictionaryDownloader.download(url: x, cancelToken: t);
/* DictionaryDownloader.download(url: y, cancelToken: t); */
void f() {
  DictionaryDownloader.download(url: a, tempDir: b);
}
''';
    final List<MethodInvocation> calls = _dictionaryDownloadCalls(
      DartSource(sample),
    );
    expect(calls, hasLength(1), reason: '注释里的调用不该被算成命中');
    expect(
      namedArgumentOf(calls.single, 'cancelToken'),
      isNull,
      reason: '注释里的 cancelToken 不该把守卫骗绿',
    );
  });
}
