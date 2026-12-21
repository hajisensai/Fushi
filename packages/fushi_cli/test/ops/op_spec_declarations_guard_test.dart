import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

final RegExp _classDecl = RegExp(
  r'^(?:abstract\s+)?(?:final\s+)?class\s+(\w+)',
  multiLine: true,
);
final RegExp _specMember = RegExp(
  r'^\s*static\s+(?:const|final)\s+OpSpec\s+(\w+)\s*=',
  multiLine: true,
);
final RegExp _specLiteral = RegExp(r'\bOpSpec(?:\.raw)?\(');

/// 源码里每条 OpSpec 声明的 `类名.成员名`（cwd 是 `packages/fushi_cli/`）。
/// 另回 `OpSpec(` / `OpSpec.raw(` 字面量的总数：不是 `static OpSpec` 字段形式的声明
/// （顶层常量、内联在别处）数不进成员集合，两个数对不上就红。
(Set<String>, int) _scanSources() {
  final Set<String> members = <String>{};
  int literals = 0;
  final List<File> files =
      Directory('lib/src/ops/specs')
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('.dart'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
  for (final File file in files) {
    final String src = file.readAsStringSync().replaceAll(
      RegExp(r'^\s*///?.*$', multiLine: true),
      '',
    );
    literals += _specLiteral.allMatches(src).length;
    final List<RegExpMatch> classes = _classDecl.allMatches(src).toList();
    for (final RegExpMatch m in _specMember.allMatches(src)) {
      final RegExpMatch owner = classes.lastWhere(
        (RegExpMatch c) => c.start < m.start,
        orElse: () => throw StateError('${file.path}：${m[1]} 不在类里'),
      );
      members.add('${owner[1]}.${m[1]}');
    }
  }
  return (members, literals);
}

void main() {
  test('表与源码一致：specs/ 里的每条 OpSpec 声明都在守卫表里', () {
    final (Set<String> members, int literals) = _scanSources();
    expect(
      members.length,
      literals,
      reason: 'specs/ 里有不是 `static const OpSpec 名 = …` 形式的声明，守卫数不到它',
    );
    expect(
      members.difference(kDeclaredOpSpecs.keys.toSet()),
      isEmpty,
      reason:
          '新声明的 OpSpec 要加进 lib/src/ops/declared_op_specs.dart 的 kDeclaredOpSpecs',
    );
    expect(
      kDeclaredOpSpecs.keys.toSet().difference(members),
      isEmpty,
      reason: 'kDeclaredOpSpecs 里有源码已经没有的声明',
    );
  });

  test('导出收到的设备备份往调用方给的路径写整库数据：必须先确认（2026-12-14 拍板）', () {
    expect(RestorePointOps.receivedExport.needsConfirmation, isTrue);
    expect(RestorePointOps.receivedExport.risk, OpRisk.write);
    expect(RestorePointOps.receivedExportTo.role, OpParamRole.writePath);
  });

  test('已声明的 OpSpec 里往调用方路径写 / 搬文件的参数都是 writePath，操作都先确认', () {
    expect(DownloadJobOps.moveTo.role, OpParamRole.writePath);
    for (final MapEntry<String, OpSpec> e in kDeclaredOpSpecs.entries) {
      for (final OpParam p in e.value.params) {
        if (p.role != OpParamRole.writePath) continue;
        expect(
          e.value.needsConfirmation,
          isTrue,
          reason: '${e.key}（${e.value.id}）的 ${p.name}',
        );
      }
    }
  });

  test('每条已声明的 OpSpec 都过登记期约束（参数正式名 + 旧名全局唯一等）', () {
    for (final MapEntry<String, OpSpec> e in kDeclaredOpSpecs.entries) {
      expect(
        () => validateOpSpec(e.value),
        returnsNormally,
        reason: '${e.key}（${e.value.id}）',
      );
      // 与实现无关地再数一遍：同一条声明里正式名 + 旧名没有重复。
      final List<String> names = <String>[
        for (final OpParam p in e.value.params) ...<String>[
          p.name,
          ...p.legacyNames,
        ],
      ];
      expect(
        names.toSet(),
        hasLength(names.length),
        reason: '${e.key}（${e.value.id}）参数名 / 旧名撞名：$names',
      );
    }
  });

  test('操作 id 在全部声明里唯一', () {
    final Map<String, String> byId = <String, String>{};
    for (final MapEntry<String, OpSpec> e in kDeclaredOpSpecs.entries) {
      final String? prior = byId[e.value.id];
      expect(prior, isNull, reason: '${e.key} 与 $prior 同 id ${e.value.id}');
      byId[e.value.id] = e.key;
    }
  });
}
