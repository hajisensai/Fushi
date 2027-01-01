// tests-for-changes: .github/workflows/**

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

/// 守卫：push / pull_request / pull_request_target 触发的 workflow，每个 job 都必须
/// 显式写 `timeout-minutes`。
///
/// 起因（2026-09-30 实测）：build-multiplatform 的 android job 没有超时，一次
/// appSmoke 模拟器卡死后占着一个槽位跑了 250 分钟——GitHub 的默认上限是 360 分钟。
/// 公开仓库只有约 20 个并发槽位（macOS 5 个），一个卡死的 job 就是几小时的排队。
/// 超时按历史实测最大耗时留约 1.5~2 倍余量（见各 job 旁的数值），只兜卡死，不卡正常
/// 慢构建。定时 / 手动 / `workflow_call` 的 workflow 不在此列：它们不和 PR / develop
/// 抢日常槽位。
///
/// 复用 job 只能在实际运行 runner 的内层声明 timeout，调用方的 uses 不算超时保护。
List<String> _jobsWithoutTimeout(
  YamlMap workflow,
  YamlMap Function(String) resolve,
) {
  final YamlMap jobs = workflow['jobs'] as YamlMap;
  return [
    for (final String job in jobs.keys.cast<String>())
      if (resolve(job)['timeout-minutes'] == null) job,
  ];
}

bool _sharesDailySlots(Object? on) {
  final Iterable<Object?> triggers = on is YamlMap
      ? on.keys
      : on is YamlList
      ? on
      : [on];
  return triggers.any({'push', 'pull_request', 'pull_request_target'}.contains);
}

void main() {
  test('判据自校验（合成语料）', () {
    const String yaml = '''
name: x
on:
  pull_request:
jobs:
  good:
    runs-on: ubuntu-latest
    timeout-minutes: 30
    steps:
      - run: echo
  reusable:
    uses: ./.github/workflows/other.yml
  bad:
    runs-on: ubuntu-latest
    steps:
      - name: step with nested timeout-minutes does not count
        timeout-minutes: 5
        run: echo
''';
    final YamlMap sample = loadYaml(yaml) as YamlMap;
    expect(_sharesDailySlots(sample['on']), isTrue);
    expect(
      _jobsWithoutTimeout(sample, (String id) => sample['jobs'][id] as YamlMap),
      ['reusable', 'bad'],
    );
    expect(
      _sharesDailySlots(loadYaml('schedule:\n  - cron: "0 0 * * *"\n')),
      isFalse,
    );
  });

  test('PR / push 触发的 workflow 每个 job 都有 timeout-minutes', () {
    final List<File> workflows = Directory('../.github/workflows')
        .listSync()
        .whereType<File>()
        .where((File f) => f.path.endsWith('.yml') || f.path.endsWith('.yaml'))
        .toList();
    expect(workflows.length, greaterThan(10)); // 规模哨兵
    int scanned = 0;
    final List<String> offenders = <String>[];
    for (final File f in workflows) {
      final String file = f.uri.pathSegments.last;
      final YamlMap yaml = workflowYaml(file);
      if (!_sharesDailySlots(yaml['on']) &&
          !workflowTriggers(file).any(_sharesDailySlots)) {
        continue;
      }
      scanned++;
      for (final String job in _jobsWithoutTimeout(
        yaml,
        (String id) => workflowJob(file, id),
      )) {
        // 调用另一个入口不占机器，它的 job 按那个文件扫。
        final Object? uses = (yaml['jobs'] as YamlMap)[job]['uses'];
        if (uses != null && identical(workflowJob(file, job)['uses'], uses)) {
          continue;
        }
        offenders.add('${f.uri.pathSegments.last}: $job');
      }
    }
    expect(scanned, greaterThan(5)); // 规模哨兵：判据塌了就扫不到任何 workflow
    expect(
      offenders,
      isEmpty,
      reason:
          '没有 timeout-minutes 的 job 卡死时占一个槽位到 360 分钟（2026-09-30 '
          'appSmoke 实测 250 分钟）。按历史最大耗时留余量补上：\n'
          '${offenders.join('\n')}',
    );
  });
}
