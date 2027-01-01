// 守卫：PR 上默认只跑快门；过期的 run 自己消失（docs/agent/ci.md「过期 run」）。
//
// 起因（2026-12-31 实测）：约 290 个 run 在排队、只有几个在跑，领到机器要等 40 分钟以上。约 96 个属于
// 已经合入的 PR，约 121 个是 develop 上早被后一次取代的 push run；专门清理它们的 workflow 自己也在排队。
// 根因是「撤掉过期 run」要靠另一个 run 来做，且每条 workflow 各写各的并发策略、没人核对。
//
// 按事件求值并发组与 job 条件（../helpers/workflow_expression.dart），不比字面写法。扫描面是
// ../.github/workflows/ 下全部文件，新加一条就要过这里。
import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart' show ciYamlSourcePaths;
import '../helpers/workflow_expression.dart';
import '../helpers/workflow_yaml.dart';

enum _Tier {
  /// 每条 PR、每次推送都跑：很快给出结论的检查。
  everyPr,

  /// 只有改到它自己的输入（一个子系统）才跑。
  ownPaths,

  /// 重活：进 develop 的 PR 默认不跑，`full-ci` 标签打开；合并后另有覆盖。
  fullCiLabel,

  /// 只在 PR 关闭时跑的清理。
  onClose,
}

/// PR 触发的 workflow 全表。合并不等 CI，所以 PR 上只留快门；加一行之前先答：它几分钟内给得出结论吗？
/// 给不出就走 [_Tier.fullCiLabel]，并说明合并后由谁覆盖。
const Map<String, _Tier> _prWorkflows = <String, _Tier>{
  'main.yml': _Tier.everyPr,
  'history-guard.yml': _Tier.everyPr,
  'pr-merge-gate.yml': _Tier.everyPr,
  'ci-config-gate.yml': _Tier.ownPaths,
  'leaderboard-worker.yml': _Tier.ownPaths,
  'rwkv-train.yml': _Tier.ownPaths,
  'server-docker.yml': _Tier.ownPaths,
  'server-gate.yml': _Tier.ownPaths,
  // 各原生库自己的门：develop 上没有第二处跑它们的 release 测试。
  'native-compute-gate.yml': _Tier.ownPaths,
  'native-fsrs-gate.yml': _Tier.ownPaths,
  'native-fushidicts-gate.yml': _Tier.ownPaths,
  'native-galgame-gate.yml': _Tier.ownPaths,
  'native-music-gate.yml': _Tier.ownPaths,
  'native-p2p-gate.yml': _Tier.ownPaths,
  'native-rwkv-gate.yml': _Tier.ownPaths,
  'native-shell-thumbs-gate.yml': _Tier.ownPaths,
  'native-torrent-gate.yml': _Tier.ownPaths,
  'native-web-core-gate.yml': _Tier.ownPaths,
  // 合并后：release-desktop.yml 每次 push 编三个桌面 / Apple 平台，其余由夜间整轮覆盖。
  'build-multiplatform.yml': _Tier.fullCiLabel,
  // 合并后：自己的 develop push。
  'golden-tests.yml': _Tier.fullCiLabel,
  'cache-cleanup.yml': _Tier.onClose,
};

/// 每条 PR 都可能占机器的 job。往 [_Tier.everyPr] 的 workflow 加 job 要改这里。
const Map<String, Set<String>> _everyPrJobs = <String, Set<String>>{
  'main.yml': <String>{
    'plan',
    'host-test-libs',
    'browser-extension',
    'package-tests',
    'build',
    'unit-tests', // 只在 full 时跑（full-ci 标签、进 main、判不出改动）。
    'affected-tests',
    'merge-permission',
    'ci-failure',
    'ci-required',
  },
  'history-guard.yml': <String>{'no-old-history'},
  'pr-merge-gate.yml': <String>{'author-allowlist'}, // 名单内作者跳过。
};

/// 不按分支归并 push run 的，和原因。
const Map<String, String> _pushKeepsEvery = <String, String>{
  'feedback-link.yml': 'main 的 push 只登记 distinct 的提交，被取代的那次补不出范围；develop 照常归并',
};

Map<String, Object?> _pr(
  String action, {
  int number = 7,
  bool merged = false,
  List<String> labels = const <String>[],
  String base = 'develop',
}) => <String, Object?>{
  'workflow': 'W',
  'event_name': 'pull_request',
  'repository': 'o/r',
  'run_id': action.hashCode,
  'sha': action,
  'base_ref': base,
  // 合并后的 closed 事件，github.ref 是目标分支，不是 refs/pull/N/merge。
  'ref': merged ? 'refs/heads/$base' : 'refs/pull/$number/merge',
  'event': <String, Object?>{
    'action': action,
    'pull_request': <String, Object?>{
      'number': number,
      'merged': merged,
      'user': <String, Object?>{'login': 'someone'},
      'labels': <Object?>[
        for (final String l in labels) <String, Object?>{'name': l},
      ],
      'head': <String, Object?>{
        'repo': <String, Object?>{'full_name': 'o/r'},
      },
      'base': <String, Object?>{'ref': base},
    },
  },
};

Map<String, Object?> _push(String sha, {String branch = 'develop'}) =>
    <String, Object?>{
      'workflow': 'W',
      'event_name': 'push',
      'repository': 'o/r',
      'run_id': sha,
      'sha': sha,
      'ref': 'refs/heads/$branch',
      'ref_name': branch,
      'event': <String, Object?>{'after': sha},
      // release-desktop.yml 的第一次全部跳过，真干活的是第二次（tool/release_desktop_start.py）。
      'run_attempt': 2,
    };

({String group, bool cancel}) _concurrency(
  YamlMap workflow,
  Map<String, Object?> github,
) {
  final YamlMap c = workflow['concurrency'] as YamlMap;
  final ExpressionContext context = <String, Object?>{'github': github};
  return (
    group: '${evaluateTemplate('${c['group']}', context)}',
    // 写成字面量 true 时求值得到的是文本。
    cancel:
        '${evaluateTemplate('${c['cancel-in-progress']}', context)}' == 'true',
  );
}

/// [workflow] 在 PR / push 上违反并发策略的地方。
List<String> _problems(String file, YamlMap workflow) {
  final YamlMap on = workflow['on'] as YamlMap;
  final bool pr = on.containsKey('pull_request');
  final bool push = on.containsKey('push');
  if (!pr && !push) return const <String>[];
  final Object? c = workflow['concurrency'];
  if (c is! YamlMap || c['group'] == null || c['cancel-in-progress'] == null) {
    return <String>['$file：没有声明 concurrency 的 group 与 cancel-in-progress'];
  }
  final List<String> out = <String>[];
  if (pr && _prWorkflows[file] != _Tier.onClose) {
    final List<Object?> types =
        (on['pull_request'] as YamlMap?)?['types'] as YamlList? ??
        const <Object?>[];
    if (!types.contains('closed')) {
      out.add('$file：pull_request 没监听 closed，PR 合入 / 关闭后它的 run 一直排着');
    }
    final ({String group, bool cancel}) pushed = _concurrency(
      workflow,
      _pr('synchronize'),
    );
    for (final bool merged in <bool>[true, false]) {
      final Map<String, Object?> closed = _pr('closed', merged: merged);
      final ({String group, bool cancel}) now = _concurrency(workflow, closed);
      final String what = merged ? '合入' : '关闭';
      if (now.group != pushed.group || !now.cancel) {
        out.add('$file：PR $what时撤不掉自己的 run（组 ${now.group}，原来 ${pushed.group}）');
      }
      if (jobsStarted(workflow, closed) case final Set<String> ran
          when ran.isNotEmpty) {
        out.add('$file：PR $what时 ${ran.join('、')} 还要占一台机器');
      }
    }
    if (_concurrency(workflow, _pr('synchronize', number: 8)).group ==
        pushed.group) {
      out.add('$file：不同 PR 落在同一组，会互相取消');
    }
    if (push && _concurrency(workflow, _push('a')).group == pushed.group) {
      out.add('$file：PR 与 develop 落在同一组');
    }
  }
  if (push) {
    final List<String> branches =
        ((on['push'] as YamlMap?)?['branches'] as YamlList? ??
                const <Object?>[])
            .cast<String>();
    if (branches.isEmpty) out.add('$file：push 没有限定分支');
    for (final String branch in branches) {
      if (branch != 'develop' && branch != 'main') continue;
      final ({String group, bool cancel}) a = _concurrency(
        workflow,
        _push('a', branch: branch),
      );
      if (a.cancel) {
        out.add('$file：$branch 的 push 会打断正在跑的那次，连续合入时一次都跑不完');
      }
      if (a.group != _concurrency(workflow, _push('b', branch: branch)).group &&
          !(branch == 'main' && _pushKeepsEvery.containsKey(file))) {
        out.add('$file：$branch 上每次 push 各占一条 run，被取代的不会消失');
      }
    }
  }
  return out;
}

void main() {
  final Map<String, YamlMap> workflows = <String, YamlMap>{
    for (final String path in ciYamlSourcePaths(ciRepoRoot))
      if (path.startsWith('.github/workflows/'))
        path.split('/').last: workflowYaml(path.split('/').last),
  };

  test('PR 触发的 workflow 都在表里，一条不多一条不少', () {
    expect(workflows.length, greaterThan(30));
    expect(
      <String>{
        for (final MapEntry<String, YamlMap> w in workflows.entries)
          if ((w.value['on'] as YamlMap).keys.any(
            (Object? k) => '$k'.startsWith('pull_request'),
          ))
            w.key,
      },
      _prWorkflows.keys.toSet(),
      reason:
          '合并不等 CI，PR 上默认只许快门。新 workflow 先定它属于哪一档（_Tier），'
          '重活用 full-ci 标签打开，不要默认在每条 PR 上排队',
    );
  });

  test('桌面 push 轮的第一次不占机器，也不进第二次排队的组', () {
    final YamlMap desktop = workflowYaml('release-desktop.yml');
    final Map<String, Object?> first = <String, Object?>{
      ..._push('a'),
      'run_attempt': 1,
    };
    expect(jobsStarted(desktop, first), isEmpty);
    expect(jobsStarted(desktop, _push('a')), contains('windows'));
    expect(
      _concurrency(desktop, first).group,
      isNot(_concurrency(desktop, _push('b')).group),
    );
  });

  test('push / PR 触发的 workflow 都声明并发策略，过期 run 不占机器', () {
    final List<String> problems = <String>[
      for (final MapEntry<String, YamlMap> w in workflows.entries)
        ..._problems(w.key, w.value),
    ];
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('每一档名副其实', () {
    for (final MapEntry<String, _Tier> e in _prWorkflows.entries) {
      final YamlMap workflow = workflows[e.key]!;
      final YamlMap trigger = workflow['on']['pull_request'] as YamlMap;
      switch (e.value) {
        case _Tier.everyPr:
          final YamlMap jobs = workflow['jobs'] as YamlMap;
          expect(
            jobs.keys.toSet(),
            _everyPrJobs[e.key],
            reason: '${e.key}：每条 PR 都跑的 workflow 多了 / 少了 job',
          );
          for (final String id in jobs.keys.cast<String>()) {
            expect(
              '${workflowJob(e.key, id)['runs-on']}',
              contains('ubuntu'),
              reason: '${e.key}/$id：快门不占 Windows / macOS 机器',
            );
          }
        case _Tier.ownPaths:
          final List<String> paths = (trigger['paths'] as YamlList)
              .cast<String>();
          expect(paths, isNotEmpty, reason: e.key);
          for (final String wide in <String>[
            '**',
            'fushi/**',
            'fushi/lib/**',
            'packages/**',
            'native/**',
            '**.dart',
          ]) {
            expect(
              paths,
              isNot(contains(wide)),
              reason: '${e.key}：$wide 几乎每条 PR 都命中，等于默认跑',
            );
          }
        case _Tier.fullCiLabel:
          expect(
            jobsStarted(workflow, _pr('synchronize')),
            isEmpty,
            reason: '${e.key}：没打标签的 PR 上还是占了机器',
          );
          for (final Map<String, Object?> on in <Map<String, Object?>>[
            _pr('synchronize', labels: <String>['bug', 'full-ci']),
            _pr('opened', base: 'main'),
          ]) {
            expect(jobsStarted(workflow, on), isNotEmpty, reason: e.key);
          }
        case _Tier.onClose:
          expect(trigger['types'], <String>['closed']);
          expect(
            jobsStarted(workflow, _pr('closed', merged: true)),
            isEmpty,
            reason: '合入的 PR 由 develop push 上那一次统一清',
          );
          expect(jobsStarted(workflow, _pr('closed')), isNotEmpty);
      }
    }
  });

  test('变异：旧写法与常见错写都红', () {
    String yaml({
      String types = '[opened, synchronize, reopened, closed]',
      String group =
          r'${{ github.workflow }}-'
          r'${{ github.event.pull_request.number || github.ref }}',
      String cancel = r"${{ github.event_name == 'pull_request' }}",
      String condition = r"${{ github.event.action != 'closed' }}",
    }) =>
        '''
on:
  pull_request:
    types: $types
  push:
    branches: [develop]
concurrency:
  group: $group
  cancel-in-progress: $cancel
jobs:
  a:
    if: $condition
  b:
    needs: a
''';
    List<String> of(String text) =>
        _problems('x.yml', loadYaml(text) as YamlMap);
    expect(of(yaml()), isEmpty);
    expect(of(yaml(types: '[opened, synchronize]')), hasLength(1));
    // 合入后 github.ref 是 develop：撤不到自己的，还撞进 develop 的组。
    expect(
      of(yaml(group: r'${{ github.workflow }}-${{ github.ref }}')),
      contains(contains('PR 合入时撤不掉')),
    );
    expect(of(yaml(cancel: 'false')), contains(contains('撤不掉')));
    expect(of(yaml(cancel: 'true')), contains(contains('一次都跑不完')));
    expect(of(yaml(condition: 'always()')), contains(contains('a、b 还要占一台机器')));
    expect(
      of(
        yaml(
          group: r'x-${{ github.event.pull_request.number || github.run_id }}',
        ),
      ),
      contains(contains('被取代的不会消失')),
    );
    expect(
      of('on:\n  push:\n    branches: [develop]\njobs:\n  a: {}\n'),
      contains(contains('没有声明 concurrency')),
    );
    // 依赖被跳过的 job，条件里写了 !cancelled() 就照跑。
    expect(
      of(yaml().replaceFirst('needs: a', 'needs: a\n    if: "!cancelled()"')),
      contains(contains('b 还要占一台机器')),
    );
  });
}
