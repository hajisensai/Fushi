// tests-for-changes: fushi/lib/**
// tests-for-changes: fushi/test/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/test/**
// tests-for-changes: packages/*/*

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';

import '../helpers/source_corpus.dart';

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('构造操作目录时不应访问 ref');
}

/// 每个可撤销写操作的条件撤销都要有行为测试（对齐守卫，只许减不许增）。
///
/// 「有」的判据：`fushi/test` 或任一 `packages/*/test` 里有一份测试文件同时写到这个操作
/// 的 id（字符串字面量）、撤销成功（`OpUndoStatus.done`）与撤销被判冲突
/// （`OpUndoStatus.superseded`）——即这份文件验过「正向执行后撤销回到前态」和「改过拥有
/// 的字段之后撤销不覆盖用户的改动」两条。
///
/// 还没有行为测试的存量按 id 记在 [_baselinePath]，只许减：新加的可撤销操作没有这样的
/// 测试 → 红；给存量补上测试后它仍在基线里 → 红（删掉那一行）。缩小基线：
/// `FUSHI_OP_UNDO_COVERAGE_WRITE=1 dart tool/heavy.dart --here=write-baseline -- flutter test test/ops/op_undo_contract_coverage_test.dart --no-pub`
/// （实际缺口有任何一项不在现有基线里时拒绝写）。
const String _baselinePath = 'test/ops/goldens/op_undo_contract_uncovered.json';

List<SourceFile> _testSources() => <SourceFile>[
  ...dartSourcesUnder('test'),
  for (final Directory pkg
      in Directory('../packages').listSync().whereType<Directory>().toList()
        ..sort((Directory a, Directory b) => a.path.compareTo(b.path)))
    if (Directory('${pkg.path}/test').existsSync())
      ...dartSourcesUnder('${pkg.path.replaceAll(r'\', '/')}/test'),
];

void main() {
  test('可撤销写操作都有条件撤销的行为测试（存量缺口只许减）', () {
    final OpContext context = OpContext(ref: _UnusedRef());
    final OpCatalog catalog = buildAppOpCatalog(
      context,
      buildDomainOpRoutes(context),
    );
    final List<String> undoable = <String>[
      for (final FushiOp op in catalog.ops)
        if (op.undo != null) op.id,
    ]..sort();
    expect(undoable, isNotEmpty);

    final List<String> proving = <String>[
      for (final SourceFile f in _testSources())
        if (f.text.contains('OpUndoStatus.done') &&
            f.text.contains('OpUndoStatus.superseded'))
          f.text,
    ];
    bool covered(String id) =>
        proving.any((String text) => text.contains("'$id'"));
    final List<String> uncovered = <String>[
      for (final String id in undoable)
        if (!covered(id)) id,
    ];

    final File file = File(_baselinePath);
    final List<String> baseline = file.existsSync()
        ? (jsonDecode(file.readAsStringSync()) as List<Object?>).cast<String>()
        : const <String>[];
    final List<String> added = <String>[
      for (final String id in uncovered)
        if (!baseline.contains(id)) id,
    ];
    if (Platform.environment['FUSHI_OP_UNDO_COVERAGE_WRITE'] == '1') {
      expect(
        added,
        file.existsSync() ? isEmpty : anything,
        reason: '基线只许缩小：先给这些操作补条件撤销测试',
      );
      file.writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert(uncovered)}\n',
      );
      return;
    }
    expect(
      added,
      isEmpty,
      reason:
          '这些可撤销操作没有条件撤销的行为测试（同一份测试里写到 op id、'
          'OpUndoStatus.done 与 OpUndoStatus.superseded）：\n${added.join('\n')}',
    );
    final List<String> stale = <String>[
      for (final String id in baseline)
        if (!uncovered.contains(id)) id,
    ];
    expect(
      stale,
      isEmpty,
      reason:
          '这些操作已有测试或已不可撤销 / 已删除，从 $_baselinePath 删掉：\n'
          '${stale.join('\n')}',
    );
  });
}
