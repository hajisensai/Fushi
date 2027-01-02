import 'package:analyzer/dart/ast/ast.dart'
    show FunctionDeclaration, MethodInvocation;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart' show DartSource, DeclKind, nodesOf;
import '../helpers/source_guard.dart';

void main() {
  final DartSource backup = DartSource.file(
    'lib/src/sync/sync_settings_schema/backup.part.dart',
  );
  final String flowBody = maskCommentsAndStrings(
    backup.bodyCode('runBackupExportFlow'),
  );

  test(
    'desktop backup export treats a cancelled save dialog as cancellation',
    () {
      final int save = flowBody.indexOf('await FilePicker.platform.saveFile(');
      final int cancelled = flowBody.indexOf('cancelled = true');
      final int returned = flowBody.indexOf('if (cancelled) return;');
      final int success = flowBody.indexOf('t.backup_export_success');
      expect(save, isNonNegative);
      expect(cancelled, greaterThan(save));
      expect(returned, greaterThan(cancelled));
      expect(success, greaterThan(returned), reason: '取消必须在成功提示之前 return');
    },
  );

  test('备份打包的所有权不在设置行的 State 上', () {
    // 根因：「本地备份」是可折叠分区，收起时整棵 rows 子树从 widget tree 移除、
    // 那一行的 State 随之 dispose。旧实现把整个导出流程写在 State 的方法里，打包
    // 之后有一句 `if (!mounted) return;` —— 折叠一下，已经打完的 zip 连同分享/
    // 另存/成功提示全被丢掉，观感就是「点一下折叠箭头，备份被取消了」。
    //
    // 结构上根治：流程搬到**库级函数**。顶层函数根本看不到 State 的 mounted，
    // 这类丢结果的写法于是无从产生。下面钉的就是这个结构。
    final FunctionDeclaration exportFlow =
        backup.declaration('runBackupExportFlow', kind: DeclKind.function)
            as FunctionDeclaration;
    expect(exportFlow.returnType?.toSource(), 'Future<void>');
    expect(exportFlow.functionExpression.body.isAsynchronous, isTrue);

    expect(
      nodesOf<MethodInvocation>(backup.unit).where(
        (MethodInvocation call) => call.methodName.name == 'createBackup',
      ),
      hasLength(1),
      reason: '打包入口只应有一处。',
    );
    expect(
      flowBody,
      contains('service.createBackup('),
      reason: '打包必须发生在 runBackupExportFlow 里。',
    );

    final String state = backup.typeCode('_BackupExportWidgetState');
    expect(state, contains('extends State<'));
    expect(
      maskCommentsAndStrings(state),
      isNot(contains('createBackup(')),
      reason: '设置行的 State 里不得再直接打包 —— 它会随分区折叠被销毁。',
    );
  });

  test('每次导出前先清掉上一次遗留的备份包', () {
    // 移动端走系统分享面板，非结果变体的 Future 在面板呈现后就完成，拿不到「用户
    // 存完了」的时机，所以当场删会把文件从接收方手里抽走。旧实现的
    // `finally { tmpFile.delete() }` 只写在桌面分支里，于是移动端一次都没删过：
    // 每导出一次就永久堆一份完整备份（可能几 GB），存储页里也没有删除入口。
    final int sweep = flowBody.indexOf('_sweepStaleBackupArchives(');
    final int pack = flowBody.indexOf('service.createBackup(');
    expect(sweep, greaterThanOrEqualTo(0), reason: '导出流程必须清理上一次遗留的备份包。');
    expect(sweep, lessThan(pack), reason: '清理必须发生在打包之前 —— 打完再清会把这一次的成果也删掉。');
  });
}
