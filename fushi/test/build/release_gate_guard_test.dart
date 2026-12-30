// tests-for-changes: .github/workflows/**
// 发包前强制门（2026-12-30 用户拍板）：管理员合并不再等 CI，改成任何通道的包推送之前必须过门。
//
// 门失效是静默的——包照发、CI 照绿，所以这里钉住每一条发包路都经过它：
//   1. release.yml 的 tests 没有跳过的开关，全绿才写 commit status `release-gate`；
//   2. release-desktop.yml 每个发布 job 都要 release-gate job 说 passed；
//   3. 能触发桌面发布的路径都会触发 release.yml，否则那次提交永远等不到章。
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
    final YamlMap seal = workflowSteps(
      'release.yml',
      'mark-publishable',
    ).single;
    expect(seal['run'], contains('-f state=success -f context=release-gate'));
    expect(seal['run'], contains(r'/statuses/$GITHUB_SHA"'));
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

  test('能触发桌面发布的路径都会触发 release.yml', () {
    List<String> pushPaths(String file) =>
        (workflowYaml(file)['on']['push']['paths'] as YamlList).cast<String>();
    final List<String> android = pushPaths('release.yml');
    // `*` 只在一层目录里通配，`**` 跨层；够本清单用。
    bool covered(String path) => android.any(
      (String glob) => RegExp(
        '^${RegExp.escape(glob).replaceAll(r'\*\*', '.+').replaceAll(r'\*', '[^/]*')}\$',
      ).hasMatch(path),
    );
    expect(
      pushPaths(
        'release-desktop.yml',
      ).where((String p) => !p.startsWith('!') && !covered(p)),
      isEmpty,
      reason: '只改这些路径的提交会出桌面包，却没有 release.yml 的测试结果，永远发不出去',
    );
  });
}
