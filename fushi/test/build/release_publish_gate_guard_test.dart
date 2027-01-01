// 发布 workflow 的结构：两条都拆成「构建 job（只构建 / 签名 / 上传 run artifact）」+
// 「发布 job（所有对外动作）」。发布不等人批准（2027-01-01 用户要求去掉 2026-10-17 的
// 审批门），所以没有人在最后看一眼，挡在前面的必须写在 workflow 里：
//   1. 对外动作（GitHub Release、更新清单、反馈回填、main 同步、TestFlight、打 tag）
//      只能出现在等齐构建与发包门的发布 job 里；
//   2. 手动发的正式 / 测试版缺一个桌面平台就不发；
//   3. 发布 job 取包的 artifact 保留期盖住 30 天的重跑窗口。
// 流程文档：docs/agent/release.md「手动发版」。

import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

const String _gate =
    "github.event_name == 'workflow_dispatch' && "
    "(github.event.inputs.channel == 'formal' || "
    "github.event.inputs.channel == 'beta')";

/// 无保护规则的环境：不等人。
const String _environment = 'release-auto';

/// 对外动作的特征串：出现在哪个 job，哪个 job 就必须是发布 job。
final Map<String, RegExp> _outwardActions = <String, RegExp>{
  'GitHub Release 上传 / 创建': RegExp(r'softprops/action-gh-release'),
  'gh release 改写': RegExp(
    r'\bgh release (delete|delete-asset|create|upload|edit)\b',
  ),
  '更新清单': RegExp(r'publish_update_manifest\.sh'),
  '反馈回填': RegExp(r'feedback_mark_released\.sh'),
  'git push': RegExp(r'\bgit\b[^\n]*\bpush\b'),
  'git tag': RegExp(r'\bgit\b[^\n]*\btag\b\s+(-a\s+)?v'),
  'TestFlight 上传': RegExp(r'altool --upload-app'),
};

/// 逐步检查当前模式可达的 step，包含复合 action 的内部步骤、with 参数和环境变量。
String _executable(YamlMap step) => step.span.text
    .split('\n')
    .where((String line) => !line.trimLeft().startsWith('#'))
    .join('\n');

void main() {
  // 每条 workflow：哪些 job 是发布 job、哪些是构建 job（绝不外发）、
  // 发布 job 必须等哪些构建 job。
  const Map<String, Map<String, Object>> publishJobs =
      <String, Map<String, Object>>{
        'release.yml': <String, Object>{
          'publish-android': <String>['build', 'tests'],
        },
        'release-desktop.yml': <String, Object>{
          'publish': <String>[
            'windows',
            'macos',
            'ios',
            'linux',
            'release-gate',
          ],
          'testflight': <String>['ios', 'release-gate'],
        },
      };
  const Map<String, List<String>> buildJobs = <String, List<String>>{
    'release.yml': <String>['build', 'tests'],
    'release-desktop.yml': <String>[
      'windows',
      'macos',
      'flatpak-baseapp',
      'linux',
      'ios',
    ],
  };

  test('判据自校验：对外动作特征串能命中真实写法', () {
    expect(
      _outwardActions['git push']!.hasMatch(
        'git -C "\$WORK" push -q origin HEAD:refs/heads/main',
      ),
      isTrue,
    );
    expect(
      _outwardActions['gh release 改写']!.hasMatch(
        'gh release delete-asset "\$PUBLISH_TAG" "\$asset"',
      ),
      isTrue,
    );
    expect(
      _outwardActions['gh release 改写']!.hasMatch('gh release view "\$TAG"'),
      isFalse,
    );
  });

  for (final String wf in publishJobs.keys) {
    group(wf, () {
      final YamlMap jobs = workflowYaml(wf)['jobs'] as YamlMap;

      test('发布 job 存在、不等人批准、等齐构建 job', () {
        for (final MapEntry<String, Object> e in publishJobs[wf]!.entries) {
          final YamlMap job = jobs[e.key] as YamlMap;
          expect(job['environment'], _environment, reason: e.key);
          expect(job['needs'], e.value, reason: e.key);
        }
      });

      test('构建 job 不挂环境，只有指定发布 job 挂环境', () {
        expect(jobs.keys, containsAll(buildJobs[wf]!));
        for (final String id in jobs.keys.cast<String>()) {
          final YamlMap caller = jobs[id] as YamlMap;
          final YamlMap job = workflowJob(wf, id);
          final bool publish = publishJobs[wf]!.containsKey(id);
          expect(caller.containsKey('environment'), publish, reason: id);
          expect(job.containsKey('environment'), publish, reason: id);
          if (buildJobs[wf]!.contains(id)) expect(publish, isFalse, reason: id);
        }
      });

      test('对外动作只出现在发布 job 里', () {
        final List<String> leaks = <String>[];
        int seen = 0;
        for (final String id in jobs.keys.cast<String>()) {
          final String commands = <String>[
            _executable(jobs[id] as YamlMap),
            ...workflowSteps(wf, id).map(_executable),
          ].join('\n');
          for (final MapEntry<String, RegExp> action
              in _outwardActions.entries) {
            if (!action.value.hasMatch(commands)) continue;
            seen++;
            if (jobs[id]['environment'] != _environment) {
              leaks.add('$id: ${action.key}');
            }
          }
        }
        expect(leaks, isEmpty, reason: '这些对外动作不在发布 job 里：$leaks');
        expect(seen, greaterThanOrEqualTo(3), reason: '对外动作特征串过期了');
      });
    });
  }

  test('手动发的正式 / 测试版：桌面四个平台缺一个就不发', () {
    final String when =
        workflowYaml('release-desktop.yml')['jobs']['publish']['if'] as String;
    const String all =
        "needs.windows.result == 'success' && "
        "needs.macos.result == 'success' && "
        "needs.ios.result == 'success' && "
        "needs.linux.result == 'success'";
    expect(when, contains('&& (!($_gate) || ($all)) &&'));
  });

  test('发布 job 取包的 artifact 保留期盖住 30 天重跑窗口', () {
    const String gated30 = '\${{ ($_gate) && 30 || ';
    const Map<String, String> artifacts = <String, String>{
      'Upload APK artifacts to workflow run': 'build',
      'Upload Android release channel to workflow run': 'build',
      'Upload Windows installer artifact': 'windows',
      'Upload macOS app artifact': 'macos',
      'Upload Linux Flatpak artifact': 'linux',
      'Upload Flatpak repo commit artifact': 'linux',
      'Upload iOS IPA artifact': 'ios',
      'Upload signed TestFlight IPA artifact': 'ios',
    };
    for (final MapEntry<String, String> artifact in artifacts.entries) {
      final bool android = artifact.value == 'build';
      final YamlMap upload = workflowSteps(
        android ? 'release.yml' : 'release-desktop.yml',
        artifact.value,
      ).namedStep(artifact.key);
      expect(upload['uses'], startsWith('actions/upload-artifact@'));
      expect(
        upload['with']['retention-days'],
        android
            ? '${gated30}14 }}'
            : matches(
                '^${RegExp.escape(gated30)}'
                r'\d+ }}$',
              ),
        reason: artifact.key,
      );
    }
  });

  test('Android 通道结果经 artifact 交给 publish-android，job outputs 只留开关', () {
    const String file = 'release.yml';
    final YamlMap build = workflowJob(file, 'build');
    final List<YamlMap> steps = workflowSteps(file, 'build');
    final String publish = workflowJob(file, 'publish-android').span.text;
    final Set<String> used = RegExp(
      r'steps\.channel\.outputs\.([a-z_]+)',
    ).allMatches(publish).map((RegExpMatch m) => m.group(1)!).toSet();
    expect(used, containsAll(<String>['tag', 'publish_tag', 'files', 'body']));

    // GitHub 静默丢弃「可能含 secret 值」的 job output（2026-10-17 publish_tag / files
    // 被丢，publish 拿空 tag 去 prune）。带用户数据的值一律不许再走 job outputs。
    const Set<String> switches = <String>{
      'channel',
      'publish_managed_release',
      'publish_manifest',
    };
    final String uses = workflowYaml(file)['jobs']['build']['uses'] as String;
    final YamlMap exported =
        workflowYaml(uses.split('/').last)['on']['workflow_call']['outputs']
            as YamlMap;
    expect((build['outputs'] as YamlMap).keys.toSet(), switches);
    expect(exported.keys.toSet(), switches);
    for (final String key in switches) {
      expect(build['outputs'][key], '\${{ steps.channel.outputs.$key }}');
      expect(exported[key]['value'], '\${{ jobs.build.outputs.$key }}');
    }
    expect(publish, isNot(contains('needs.build.outputs.publish_tag')));
    final YamlMap save = steps.namedStep(
      'Save Android release channel for publish job',
    );
    final String load = publish.substring(
      publish.indexOf('- name: Load Android release channel from build job'),
    );
    for (final String key in used) {
      expect(
        save['env']['CH_${key.toUpperCase()}'],
        '\${{ steps.channel.outputs.$key }}',
        reason:
            'publish 读 steps.channel.outputs.$key，build 的 Save 步骤必须把它写进 artifact',
      );
      expect(
        RegExp('for key in [^\\n]*\\b$key\\b').hasMatch(load),
        isTrue,
        reason: 'publish 的 Load 步骤必须从 artifact 还原 $key',
      );
    }
    expect(
      steps.namedStep(
        'Upload Android release channel to workflow run',
      )['with']['name'],
      r'fushi-release-channel-${{ github.sha }}',
    );
    expect(publish, contains('name: fushi-release-channel-\${{ github.sha }}'));
    expect(
      load,
      contains('refusing to publish'),
      reason: '空 tag 必须在 Load 步骤就拒绝，不能让 prune / 上传落到 Latest release',
    );
  });

  // PR #3071：Linux Flatpak 的发布步骤（镜像线上 Pages 仓库 + GPG 校验 + docker build）
  // 失败时，排在它后面、`if:` 里没有状态函数的步骤会被隐式 success() 跳过。Windows /
  // macOS / iOS 的反馈回填约定「绝不能让发布变红、也不能被别的平台拖掉」，所以 Linux
  // 段必须排在桌面 publish job 里所有反馈回填之后。
  test('桌面 publish：Linux Flatpak 步骤排在三个平台的反馈回填之后', () {
    final List<YamlMap> publish = workflowDirectSteps(
      'release-desktop.yml',
      'publish',
    );
    final int firstLinux = <String>[
      'Download Flatpak repo commit',
      'Assemble Flatpak repository',
      'Upload Flatpak repository to Pages',
      'Deploy Flatpak repository',
      'Upload Linux Flatpak to the release',
      'Publish mirror update manifest (Linux assets)',
    ].map(publish.stepIndex).reduce((int a, int b) => a < b ? a : b);
    for (final String platform in <String>['Windows', 'macOS', 'iOS']) {
      expect(
        publish.stepIndex('Backfill feedback fix releases ($platform)'),
        lessThan(firstLinux),
        reason: '$platform 反馈回填不能排在 Linux Flatpak 步骤之后（Linux 失败会把它跳过）',
      );
    }
  });
}
