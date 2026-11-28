import 'dart:io';

import 'package:fushi_lints/src/gate/budget.dart';
import 'package:fushi_lints/src/gate/repo_checks.dart';
import 'package:fushi_lints/src/ratchet.dart';
import 'package:fushi_lints/src/rules.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 真实仓库上的结构校验。同一批检查也在 `tool/gate.dart` 里跑（CI 每条 PR 都跑，
/// 不看 packages/ 有没有改动）；这里是给改规则的人一个随包测试就能看到的入口。
void main() {
  // 包测试从 packages/fushi_lints 跑，仓库根在两级之上。
  final Directory repoRoot = Directory.current.parent.parent;
  final List<RatchetedRule> rules = fushiRules();

  test('从包根跑', () {
    expect(
      File(p.join(repoRoot.path, 'fushi', 'pubspec.yaml')).existsSync(),
      isTrue,
      reason: '请从 packages/fushi_lints 包根跑测试',
    );
  });

  test('豁免表：文件存在、在作用域内、kind 归规则管、带理由、不重复', () {
    final List<String> problems = tableProblems(repoRoot, rules);
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('规则作用域内的文件都落在挂了插件的包里，没被挡在分析器之外', () {
    final List<MountProbe> probes = <MountProbe>[];
    final List<String> problems = mountProblems(
      repoRoot,
      rules,
      probes: probes,
    );
    expect(problems, isEmpty, reason: problems.join('\n'));
    expect(<String>[
      for (final MountProbe probe in probes) probe.mount.dir,
    ], containsAll(<String>['fushi', 'packages/fushi_engine']));
  });

  test('额度账本与规则源码一致', () {
    final File file = File(p.join(repoRoot.path, budgetPath));
    expect(file.existsSync(), isTrue, reason: '$budgetPath 不存在');
    expect(
      file.readAsStringSync().replaceAll('\r\n', '\n'),
      encodeBudget(budgetOf(rules)),
      reason:
          '跑 `dart run packages/fushi_lints/tool/gate.dart --write-budget` 并提交',
    );
  });
}
