// tests-for-changes: .github/workflows/**
// 发包前强制门（2026-12-30 用户拍板）：管理员合并不再等 CI，改成任何通道的包推送之前必须过门。
//
// 门失效是静默的——包照发、CI 照绿，所以这里钉住每一条发包路都经过它：
//   1. release.yml 的 tests 没有跳过的开关，全绿才写 commit status `release-gate`；
//   2. release-desktop.yml 每个发布 job 都要 release-gate job 说 passed；
// 要编桌面包的改动都会触发 release.yml，由 release_workflow_path_filter_guard_test.dart 守。
// 服务端发布（tool/server_release_plan.py）的同一判据由 tool/server_release_plan_test.py 守。
import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

void main() {
  test('release.yml：没有跳过测试的入口，tests 全绿才盖章、才发', () {
    final YamlMap release = workflowYaml('release.yml');
    final YamlMap jobs = release['jobs'] as YamlMap;
    final YamlMap inputs =
        release['on']['workflow_dispatch']['inputs'] as YamlMap;
    expect(inputs.keys.where((dynamic k) => '$k'.contains('skip')), isEmpty);
    expect(release.span.text, isNot(contains('inputs.skip')));
    for (final String job in <String>['publish-android', 'mark-publishable']) {
      expect(jobs[job]['needs'], <String>['build', 'tests'], reason: job);
      expect(
        jobs[job]['if'],
        contains(" && needs.tests.result == 'success' && "),
        reason: job,
      );
    }
    final YamlMap seal = workflowSteps('release.yml', 'mark-publishable').first;
    expect(seal['run'], contains('-f state=success -f context=release-gate'));
    expect(seal['run'], contains(r'/statuses/$GITHUB_SHA"'));
  });

  test('手动发的版：静态检查最先跑，红一片就停掉整次发版，push 不停', () {
    final YamlMap jobs = workflowYaml('release.yml')['jobs'] as YamlMap;
    final YamlMap strategy = jobs['tests']['strategy'] as YamlMap;
    expect(strategy['matrix']['part'], contains('\'["checks","packages-'));
    const String byHand =
        "github.event_name == 'workflow_dispatch' && "
        "github.event.inputs.channel != 'debug' && "
        "github.event.inputs.build_only != 'true'";
    expect(strategy['fail-fast'], '\${{ $byHand }}');
    final YamlMap stop = jobs['stop-release'] as YamlMap;
    // 只等测试：等安卓包编完就没有可停的了。
    expect(stop['needs'], <String>['tests']);
    expect(
      stop['if'],
      allOf(
        startsWith(r"${{ failure() && needs.tests.result == 'failure' && "),
        contains(' && $byHand && '),
      ),
    );
    expect(stop['permissions'], <String, String>{
      'contents': 'read',
      'actions': 'write',
    });
    final YamlMap step = (stop['steps'] as YamlList).last as YamlMap;
    expect(step['run'], 'python3 tool/release_stop.py');
    // 脚本按这个名字认出同一次发版的桌面 run。
    expect(
      step['env']['RELEASE_TITLE'],
      r'Release ${{ github.event.inputs.channel }}',
    );
    for (final String file in <String>['release.yml', 'release-desktop.yml']) {
      expect(
        workflowYaml(file)['run-name'],
        contains("format('Release {0}', github.event.inputs.channel)"),
      );
    }
    // 停下来不是过门：章与发布照旧要 tests 全绿，也没有谁等 stop-release。
    for (final MapEntry<dynamic, dynamic> e in jobs.entries) {
      expect(
        '${(e.value as YamlMap)['needs']}',
        isNot(contains('stop-release')),
        reason: '${e.key}',
      );
    }
  });

  test('只有 release.yml 写 release-gate', () {
    final List<String> writers = <String>[
      for (final String path in ciYamlFiles())
        if (ciYamlFile(
          path,
        ).readAsStringSync().contains('context=release-gate'))
          path.split('/').last,
    ];
    expect(writers, <String>['release.yml']);
  });

  test('release-desktop.yml：每个发布 job 都要拿到章', () {
    final YamlMap jobs = workflowYaml('release-desktop.yml')['jobs'] as YamlMap;
    final List<String> publishing = <String>[
      for (final MapEntry<dynamic, dynamic> e in jobs.entries)
        if ((e.value as YamlMap).containsKey('environment')) e.key as String,
    ];
    expect(publishing, <String>['testflight', 'publish']);
    for (final String job in publishing) {
      expect(jobs[job]['needs'], contains('release-gate'), reason: job);
      expect(
        jobs[job]['if'],
        contains(" && needs.release-gate.outputs.passed == 'true' && "),
        reason: job,
      );
    }
    expect(
      jobs['release-gate']['outputs']['passed'],
      r'${{ steps.gate.outputs.passed }}',
    );
    expect(
      workflowSteps('release-desktop.yml', 'release-gate').last['run'],
      'python3 tool/release_gate.py',
    );
  });
}
