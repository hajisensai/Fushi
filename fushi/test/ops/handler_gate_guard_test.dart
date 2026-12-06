// tests-for-changes: fushi/lib/src/ops/**

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/source_mask.dart';

/// 控制通道的横切门只有一个声明处（架构重构 C5）。
///
/// 「`lib/src/ops/` 里除 `op_gates.dart` 外读模块开关 / 只读 / 合规 / 平台状态的每一处都
/// 按文件登记」由 fushi_lints 规则 `fushi_ops_gate_reads` 按解析出的元素查（经局部变量、
/// 经 `gates` 别名都算，见 `packages/fushi_lints/lib/src/rules/ops_gate_reads.dart`）。
/// 这里只剩文案层面的一条：只读的拒绝文案只有一个出处。
void main() {
  test('只读的拒绝文案只有一个出处', () {
    final List<String> texts = <String>[
      for (final FileSystemEntity f in Directory('lib/src/ops').listSync())
        if (f is File &&
            f.path.endsWith('.dart') &&
            maskComments(f.readAsStringSync()).contains("'数据已迁移到新版，旧版处于只读状态'"))
          f.uri.pathSegments.last,
    ];
    expect(texts, <String>['op_gates.dart']);
  });
}
