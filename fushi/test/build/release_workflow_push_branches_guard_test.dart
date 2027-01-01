import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../tool/test_flow/ci_workflows.dart';
import '../helpers/workflow_yaml.dart';

/// 守卫：每次 push 到 develop / main，安卓与桌面 / Apple 的包都编。
///
/// 起因（2026-09-05 用户报「我怎么还是 13384 版本说是最新版本」）：桌面那条 workflow 的 push 分支被收窄成
/// `['main']`，而 develop 上的桌面调试包只有它出。Android 一路跟到 13529，桌面停在 13384，更新器诚实地报
/// 「已是最新」。这类失效与「没人推代码」完全同形，没有别的守卫会红。
///
/// 2027-01-01 起只有 release.yml 听 push，它为同一提交调用 release-desktop.yml，两边不会再分开。
void main() {
  final Directory workflowsDir = Directory('../.github/workflows');

  const String androidWorkflow = 'release.yml';
  const String desktopWorkflow = 'release-desktop.yml';

  /// 取 `on:` → `push:` 段里那行 `branches: [...]` 的清单。
  ///
  /// 只认**未被注释掉**的那一行：`# branches:` 是停用状态，停用就等于不触发，
  /// 拿它当数据会让守卫在「整个 push 块被注释掉」时静默全绿。
  List<String> pushBranches(String yaml, String label) {
    final List<String> lines = yaml.split('\n');
    int pushAt = -1;
    for (int i = 0; i < lines.length; i++) {
      if (lines[i].trimRight() == '  push:') {
        pushAt = i;
        break;
      }
    }
    expect(
      pushAt,
      isNot(-1),
      reason:
          '$label 里找不到启用中的 `  push:` 触发块——'
          '整块被注释掉或缩进变了，这条守卫的对象就没了，先修锚点',
    );

    for (int i = pushAt + 1; i < lines.length; i++) {
      final String line = lines[i];
      // 走出 push 块：回到 `  xxx:` 这一级（release: / workflow_dispatch: ...）。
      if (RegExp(r'^  \S').hasMatch(line) && !line.startsWith('  push:')) break;
      final RegExpMatch? m = RegExp(
        r'^\s+branches:\s*\[(.*)\]\s*$',
      ).firstMatch(line);
      if (m == null) continue;
      return m
          .group(1)!
          .split(',')
          .map((String s) => s.trim().replaceAll("'", '').replaceAll('"', ''))
          .where((String s) => s.isNotEmpty)
          .toList()
        ..sort();
    }
    fail('$label 的 push 块里没有启用中的 `branches: [...]` 行');
  }

  test('前置：两条发布 workflow 都在', () {
    expect(File('${workflowsDir.path}/$androidWorkflow').existsSync(), isTrue);
    expect(File('${workflowsDir.path}/$desktopWorkflow').existsSync(), isTrue);
  });

  test('两条发布 workflow 产出的平台集合确实不相交（否则本守卫的前提就没了）', () {
    final String android = File(
      '${workflowsDir.path}/$androidWorkflow',
    ).readAsStringSync();
    final String desktop = File(
      '${workflowsDir.path}/$desktopWorkflow',
    ).readAsStringSync();

    // 顶层 job 名 = 各自真正产出的东西。这一条是本守卫的**自校验**：
    // 哪天 release.yml 自己也开始出桌面产物了，「少一个分支就断更」的推理不再成立，
    // 这条会先红，提醒改守卫而不是让它继续守一个过期的理由。
    List<String> jobNames(String yaml) => yaml
        .split('\n')
        .where((String l) => RegExp(r'^  [a-z][a-z0-9_-]*:$').hasMatch(l))
        .map((String l) => l.trim().replaceAll(':', ''))
        .where(
          (String n) =>
              n != 'push' &&
              n != 'release' &&
              n != 'workflow_dispatch' &&
              n != 'workflow_call',
        )
        .toList();

    final List<String> androidJobs = jobNames(android);
    final List<String> desktopJobs = jobNames(desktop);

    expect(
      androidJobs,
      contains('build'),
      reason: '$androidWorkflow 应有 Android 构建 job',
    );
    expect(
      desktopJobs,
      containsAll(<String>['windows', 'macos']),
      reason: '$desktopWorkflow 应有桌面构建 job',
    );
    expect(
      androidJobs.any((String j) => desktopJobs.contains(j)),
      isFalse,
      reason:
          '两条 workflow 的 job 名出现重叠，说明产出可能不再不相交，'
          '请重新评估本守卫的前提',
    );
  });

  test('桌面包没有自己的 push：由 release.yml 为同一次 push 调用，develop 与 main 都编', () {
    final YamlMap triggers = workflowYaml(desktopWorkflow)['on'] as YamlMap;
    expect(
      triggers.keys,
      unorderedEquals(<String>[
        'workflow_call',
        'release',
        'workflow_dispatch',
      ]),
      reason: '$desktopWorkflow 又自己听 push：同一提交编两遍，而且两条队会落在不同提交上',
    );
    expect(
      pushBranches(
        File('${workflowsDir.path}/$androidWorkflow').readAsStringSync(),
        androidWorkflow,
      ),
      <String>['develop', 'main'],
    );
    final YamlMap call =
        (workflowYaml(androidWorkflow)['jobs'] as YamlMap)['desktop']
            as YamlMap;
    expect(call['uses'], './.github/workflows/$desktopWorkflow');
    expect(call['secrets'], 'inherit');
    // 手动发版和 release 事件由它自己起一轮，这里再调用就编两遍。
    expect(
      ciConditionConjuncts(call['if'] as String),
      containsAll(<String>[
        "github.event_name == 'push'",
        "needs.suite-timings-pick.outputs.desktop == 'true'",
      ]),
    );
    expect(
      workflowSteps(
        androidWorkflow,
        'suite-timings-pick',
      ).map((YamlMap s) => s['run']),
      contains('python3 tool/release_desktop_due.py'),
    );
  });

  test('调用方给够被调用的每个 job 要的权限：少一个 GitHub 就不让整轮开跑', () {
    final YamlMap granted =
        ((workflowYaml(androidWorkflow)['jobs'] as YamlMap)['desktop']
                as YamlMap)['permissions']
            as YamlMap;
    const List<String> order = <String>['none', 'read', 'write'];
    (workflowYaml(desktopWorkflow)['jobs'] as YamlMap).forEach((
      dynamic job,
      dynamic body,
    ) {
      final YamlMap? wanted = (body as YamlMap)['permissions'] as YamlMap?;
      expect(wanted, isNotNull, reason: '$job 没有自己的权限，会拿到调用方的全部');
      wanted!.forEach((dynamic scope, dynamic level) {
        expect(
          order.indexOf(granted[scope] as String? ?? 'none'),
          greaterThanOrEqualTo(order.indexOf(level as String)),
          reason: '$job 要 $scope: $level',
        );
      });
    });
  });
}
