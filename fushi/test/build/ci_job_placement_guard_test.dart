// 守卫：每个 workflow 的每个 job 都登记了归属——由自己的机器代跑，还是只能在 GitHub 托管机上跑、为什么
// （fushi/tool/test_flow/ci_job_placement.dart；docs/agent/ci.md「哪些 job 由自己的机器代跑」）。
//
// 新加的 job 没登记就红：不登记就没人想过它该不该占托管机，2026-12-31 的积压就是这样攒出来的。
// 拿着凭据的 job 只能托管：签名、发布、写仓库的权限不许离开仓库的 secrets。
import 'package:test/test.dart';

import '../../tool/test_flow/shared_jobs.dart' show kSharedJobs;
import '../../tool/test_flow/ci_job_placement.dart';
import '../../tool/test_flow/ci_workflows.dart' show ciYamlSourcePaths;
import '../../tool/test_flow/unit_status.dart' show kUnitContextPrefix;
import '../helpers/workflow_yaml.dart';

/// 打进包里的公开服务密钥：自己的机器上是空桩，测试照样成立（provide-baked-secrets）。
const Set<String> _baked = <String>{
  'TMDB_API_KEY',
  'OPENSUBTITLES_API_KEY',
  'GOOGLE_OAUTH_CLIENT_SECRET',
  'DANDANPLAY_APP_ID',
  'DANDANPLAY_APP_SECRET',
  'ACOUSTID_API_KEY',
};

/// 一个 job 拿着的、离不开仓库的东西。
List<String> _credentials(YamlMap workflow, YamlMap job) {
  final Object? permissions =
      job['permissions'] ?? workflow['permissions'] ?? 'write-all';
  return <String>[
    if (permissions is String && permissions.contains('write')) permissions,
    if (permissions is YamlMap)
      for (final MapEntry<Object?, Object?> p in permissions.entries)
        // 代跑的结果本身就是一条 commit status。
        if (p.value == 'write' && p.key != 'statuses') '${p.key}: write',
    if (job['secrets'] == 'inherit') 'secrets: inherit',
    for (final RegExpMatch m in RegExp(
      r'secrets\.([A-Za-z0-9_]+)',
    ).allMatches('$job'))
      if (!_baked.contains(m[1]!)) m[1]!,
  ];
}

/// [job] 现在在哪几种托管机上跑。
Set<CiMachine> _runners(YamlMap job) {
  final YamlMap? matrix = job['strategy']?['matrix'] is YamlMap
      ? job['strategy']['matrix'] as YamlMap
      : null;
  final String runsOn = '${job['runs-on']}';
  final List<String> names = !runsOn.contains(r'${{')
      ? <String>[runsOn]
      : <String>[
          for (final Object? os in matrix?['os'] as YamlList? ?? <Object?>[])
            '$os',
          for (final Object? it
              in matrix?['include'] as YamlList? ?? <Object?>[])
            '${(it! as YamlMap)['os']}',
        ];
  return <CiMachine>{
    for (final String n in names)
      if (n.startsWith('windows'))
        CiMachine.windows
      else if (n.startsWith('macos') || n.startsWith('xcode'))
        CiMachine.macos
      else if (n.startsWith('ubuntu'))
        CiMachine.linux
      else
        throw StateError('不认识的机器 $n（$runsOn）'),
  };
}

List<String> _problems(
  Map<String, YamlMap> workflows,
  Map<String, CiPlacement> table,
) {
  final Map<String, (YamlMap, YamlMap)> jobs = <String, (YamlMap, YamlMap)>{
    for (final MapEntry<String, YamlMap> w in workflows.entries)
      for (final MapEntry<Object?, Object?> j
          in (w.value['jobs'] as YamlMap).entries)
        // 调用另一个入口（release.yml 的 desktop）不占机器，它的 job 在那个文件里登记。
        if (!workflows.containsKey(
          '${(j.value! as YamlMap)['uses'] ?? ''}'.split('/').last,
        ))
          '${w.key}/${j.key}': (w.value, j.value! as YamlMap),
  };
  return <String>[
    for (final String id in jobs.keys)
      if (!table.containsKey(id)) '$id：没登记归属',
    for (final String id in table.keys)
      if (!jobs.containsKey(id)) '$id：登记了，但没有这个 job',
    for (final MapEntry<String, CiPlacement> e in table.entries)
      if (jobs[e.key] case (
        final YamlMap workflow,
        final YamlMap job,
      )) ...<String>[
        if (e.value.why != null && e.value.note.isEmpty) '${e.key}：没写为什么',
        if (e.value.why == null) ...<String>[
          if (e.value.status == null && !e.value.note.contains('期：'))
            '${e.key}：还没接上，也没写哪一期接',
          if (e.value.status case final String s
              when !s.startsWith(kUnitContextPrefix) &&
                  !kSharedJobs.any((String j) => s.startsWith('$j/')))
            '${e.key}：没有谁写状态 $s',
          for (final String c in _credentials(workflow, job))
            '${e.key}：拿着 $c，只能托管',
          if (!job.containsKey('uses'))
            if (_runners(job) case final Set<CiMachine> on
                when on.difference(e.value.on).isNotEmpty ||
                    e.value.on.difference(on).isNotEmpty)
              '${e.key}：现在跑在 ${on.map((CiMachine m) => m.name).join('、')}，登记的不是',
        ],
      ],
  ];
}

void main() {
  final Map<String, YamlMap> workflows = <String, YamlMap>{
    for (final String path in ciYamlSourcePaths(ciRepoRoot))
      if (path.startsWith('.github/workflows/') &&
          // 各平台的构建按调用它的地方登记：同一份构建在这边是检查，在那边是安装包。
          !path.split('/').last.startsWith('_build-'))
        path.split('/').last: workflowYaml(path.split('/').last),
  };

  test('每个 job 都登记了归属，名副其实', () {
    expect(workflows.length, greaterThan(30));
    final List<String> problems = _problems(workflows, kCiJobPlacement);
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('变异：漏登、多登、拿着凭据、机器不对都红', () {
    List<String> of(
      String job, {
      CiPlacement? line,
      String permissions = 'contents: read',
    }) => _problems(
      <String, YamlMap>{
        'x.yml':
            loadYaml('permissions: {$permissions}\njobs:\n  a: {$job}\n')
                as YamlMap,
      },
      <String, CiPlacement>{'x.yml/a': ?line},
    );
    const CiPlacement ours = CiPlacement.ours(<CiMachine>{
      CiMachine.linux,
    }, note: '三期：x');
    const String linux = 'runs-on: ubuntu-latest';
    expect(of(linux, line: ours), isEmpty);
    expect(of(linux), <String>['x.yml/a：没登记归属']);
    expect(
      _problems(const <String, YamlMap>{}, <String, CiPlacement>{'x/a': ours}),
      <String>['x/a：登记了，但没有这个 job'],
    );
    expect(of(linux, line: ours, permissions: 'contents: write'), <String>[
      'x.yml/a：拿着 contents: write，只能托管',
    ]);
    expect(
      of(
        '$linux, env: {A: "\${{ secrets.DEVELOP_PUSH_KEY }}", '
        'B: "\${{ secrets.TMDB_API_KEY }}"}',
        line: ours,
      ),
      <String>['x.yml/a：拿着 DEVELOP_PUSH_KEY，只能托管'],
    );
    expect(of('runs-on: windows-2022', line: ours), hasLength(1));
    expect(
      of(linux, line: const CiPlacement.ours(<CiMachine>{CiMachine.linux})),
      <String>['x.yml/a：还没接上，也没写哪一期接'],
    );
    expect(
      of(linux, line: const CiPlacement.hosted(CiHosted.run, '')),
      <String>['x.yml/a：没写为什么'],
    );
  });
}
