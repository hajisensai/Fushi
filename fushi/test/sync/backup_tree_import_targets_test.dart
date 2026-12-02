// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import 'package:fushi/src/storage/app_storage_areas.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart' show nodesOf;
import '../helpers/source_mask.dart';

/// 备份恢复把归档里的目录树整棵换进目标区域时，会在目标**旁边**放两个同级暂存目录
/// （`<目标>.import-tmp` / `<目标>.import-old`，fushi_engine `TreeImportStaging`）。它们由
/// 登记表从 [kTreeImportTargetAreas] 派生成区域。恢复入口收的是路径字符串，所以这里钉住
/// 生产调用点：传给恢复的每个内容树根都取自 [kTreeImportTargetAreas] 里的区域——新加一棵
/// 树、或把某棵树换到别的区域而没登记，暂存目录就成了没人认领的落点，这里红。
void main() {
  // 恢复入口（`BackupRestoreService.restoreBackup` / `mergeRestoreBackup`）与沿途转发它们
  // 的函数上，接内容树根的命名参数。
  const Set<String> treeRootParameters = <String>{
    'booksRootDirectory',
    'audiobooksRootDirectory',
    'fontsRootDirectory',
    'videosRootDirectory',
    'gameCoversRootDirectory',
  };

  final Map<String, StorageArea> areasByAccess = <String, StorageArea>{
    for (final EngineStorageArea a in EngineStorageArea.values)
      'EngineStorageArea.${a.name}': a,
    for (final AppStorageArea a in AppStorageArea.values)
      'AppStorageArea.${a.name}': a,
  };

  /// [e] 是 `<枚举>.<值>.pathUnder(...)` 时返回 `<枚举>.<值>`，否则 null。
  String? areaAccessOf(Expression e) =>
      e is MethodInvocation &&
          e.methodName.name == 'pathUnder' &&
          areasByAccess.containsKey(receiverOf(e)?.toSource())
      ? receiverOf(e)!.toSource()
      : null;

  /// [variable] 在 [unit] 里绑定的区域访问（声明初值或赋值右侧是
  /// `<枚举>.<值>.pathUnder(...)`；别的绑定返回空，由调用方判「看不出来源」）。
  Set<String> bindingsOf(CompilationUnit unit, String variable) => <String>{
    for (final VariableDeclaration v in nodesOf<VariableDeclaration>(unit))
      if (v.name.lexeme == variable && v.initializer != null)
        ?areaAccessOf(v.initializer!),
    for (final AssignmentExpression a in nodesOf<AssignmentExpression>(unit))
      if (a.leftHandSide.toSource() == variable) ?areaAccessOf(a.rightHandSide),
  };

  test('生产调用点传给恢复的内容树根都取自登记的覆盖导入目标区域', () {
    final List<String> problems = <String>[];
    final Set<StorageArea> seen = <StorageArea>{};
    int sites = 0;
    for (final File f
        in Directory('lib')
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()
            .where((File f) => f.path.endsWith('.dart'))) {
      // 调用点与绑定都按语法树取：注释不是 AST 节点，注释掉的旧调用 / 绑定不算。
      final CompilationUnit unit = parseString(
        content: f.readAsStringSync(),
        throwIfDiagnostics: false,
      ).unit;
      for (final NamedArgument arg in nodesOf<NamedArgument>(unit)) {
        final String parameter = arg.name.lexeme;
        if (!treeRootParameters.contains(parameter)) continue;
        final Expression value = arg.argumentExpression;
        // 沿途转发：`fontsRootDirectory: fontsRootDirectory`。
        if (value.toSource() == parameter) continue;
        sites++;
        final String where =
            '${f.path.replaceAll(r'\', '/')}: $parameter: ${value.toSource()}';
        final String? direct = areaAccessOf(value);
        final Set<String> accesses = direct != null
            ? <String>{direct}
            : value is SimpleIdentifier
            ? bindingsOf(unit, value.name)
            : const <String>{};
        if (accesses.isEmpty) {
          problems.add('$where（看不出取自哪个区域：改成经 区域.pathUnder 取）');
          continue;
        }
        for (final String access in accesses) {
          final StorageArea area = areasByAccess[access]!;
          if (!kTreeImportTargetAreas.contains(area)) {
            problems.add('$where（$access 不在 kTreeImportTargetAreas 里）');
          } else {
            seen.add(area);
          }
        }
      }
    }
    expect(sites, greaterThan(10), reason: '扫描失效：没找到恢复调用点');
    expect(problems, isEmpty, reason: problems.join('\n'));
    // 复习媒体根不经调用方传：恢复自己从 support 根取（见下一条）。
    expect(seen, <StorageArea>{
      for (final StorageArea a in kTreeImportTargetAreas)
        if (a != EngineStorageArea.srsMedia) a,
    }, reason: 'kTreeImportTargetAreas 里有生产上没人传的目标：删掉它');
  });

  test('恢复自己取的那棵树（复习媒体）经登记的区域', () {
    final String restore = maskComments(
      File('lib/src/sync/backup_service/restore.part.dart').readAsStringSync(),
    );
    expect(
      RegExp(
        r'effSrsMediaRoot\s*=\s*wantsSrs\s*\?\s*'
        r'SrsMediaStore\.mediaRootFor\(Directory\(dbDirectory\)\)\.path',
      ).hasMatch(restore),
      isTrue,
    );
    final String store = maskComments(
      File(
        '../packages/fushi_engine/lib/srs/srs_media_store.dart',
      ).readAsStringSync(),
    );
    expect(
      RegExp(
        r'mediaRootFor\(Directory supportRoot\)\s*=>\s*'
        r'Directory\(EngineStorageArea\.srsMedia\.pathUnder\(',
      ).hasMatch(store),
      isTrue,
    );
    expect(kTreeImportTargetAreas, contains(EngineStorageArea.srsMedia));
  });

  test('恢复里的暂存目录路径只经 TreeImportStaging 拼', () {
    final String restore = maskComments(
      File('lib/src/sync/backup_service/restore.part.dart').readAsStringSync(),
    );
    expect(restore, contains('TreeImportStaging.staged.siblingOf(root)'));
    expect(restore, contains('TreeImportStaging.aside.siblingOf(root)'));
    for (final TreeImportStaging s in TreeImportStaging.values) {
      expect(
        restore,
        isNot(contains(s.suffix)),
        reason: '后缀 ${s.suffix} 只该写在 fushi_engine 的 TreeImportStaging 里',
      );
    }
  });
}
