import 'dart:io';

import 'package:test/test.dart';

import '../../tool/test_flow/ci_workflows.dart';
import '../helpers/workflow_yaml.dart';

/// 守卫「编一次，转正」的接线（docs/agent/release.md）。脚本自己的判据在
/// tool/release_promote_test.py；这里钉脚本与 workflow 之间的名字：job 或 artifact 改了名，
/// 脚本只会说「没有可用产物」照旧现编，发版悄悄慢回一小时而什么都不红。
void main() {
  const Map<String, String> jobs = <String, String>{
    'windows': 'release-desktop.yml',
    'macos': 'release-desktop.yml',
    'linux': 'release-desktop.yml',
    'ios': 'release-desktop.yml',
    'android': 'release.yml',
  };
  final String script = File('../tool/release_promote.py').readAsStringSync();

  /// (workflow, job 名, artifact 名)，取自脚本的 SOURCES。
  final List<(String, List<String>, List<String>)> sources =
      RegExp(
        r'Source\((DESKTOP|"[^"]+"), \((.*?)\),\s+\(([^)]*)\)\)',
      ).allMatches(script).map((RegExpMatch m) {
        List<String> strings(String s) => RegExp(
          '"([^"]+)"',
        ).allMatches(s).map((RegExpMatch m) => m[1]!).toList();
        return (
          m[1] == 'DESKTOP' ? 'release-desktop.yml' : strings(m[1]!).single,
          strings(m[2]!),
          strings(m[3]!),
        );
      }).toList();

  test('脚本认的每个 job 与 artifact 在 workflow 里都有', () {
    expect(sources, hasLength(5));
    for (final (String file, List<String> names, List<String> artifacts)
        in sources) {
      final YamlMap all = workflowYaml(file)['jobs'] as YamlMap;
      for (final String name in names) {
        final List<String> parts = name.split(' / ');
        final String id = parts.first.split(' ').first;
        final YamlMap? job = all[id] as YamlMap?;
        // 矩阵 job 的显示名带着取值：build (combined)。
        expect(
          parts.first,
          job?['strategy'] == null ? id : '$id (combined)',
          reason: '$file/$name',
        );
        expect(job, isNotNull, reason: '$file 没有 job ${parts.first}');
        expect(job!['name'], isNull, reason: '$file/$name：改了显示名脚本就认不出');
        if (parts.length == 2) {
          final YamlMap called =
              workflowYaml((job['uses'] as String).split('/').last)['jobs']
                  as YamlMap;
          expect(called.containsKey(parts.last), isTrue, reason: name);
          expect((called[parts.last] as YamlMap)['name'], isNull, reason: name);
        }
      }
      final YamlMap producer = all[names.first.split(' ').first] as YamlMap;
      final List<String> uploads = <String>[
        for (final YamlMap step in workflowSteps(
          file,
          names.first.split(' ').first,
        ))
          if ((step['uses'] as String? ?? '').startsWith(
            'actions/upload-artifact@',
          ))
            (step['with'] as YamlMap)['name'] as String,
      ];
      expect(producer, isNotNull);
      for (final String artifact in artifacts) {
        expect(
          uploads.any(
            (String name) =>
                <String>{
                  name,
                  // 发版时另外两种 ABI 的那几台才有后缀。
                  name.replaceFirst(
                    r"${{ inputs.part != 'combined' && format('-{0}', inputs.part) || '' }}",
                    '',
                  ),
                }.contains(
                  artifact
                      .replaceFirst(
                        'fushi-debug-',
                        r'fushi-${{ steps.channel.outputs.channel }}-',
                      )
                      .replaceAll('{sha}', r'${{ github.sha }}')
                      .replaceAll(
                        '{sequence}',
                        r'${{ steps.channel.outputs.release_sequence }}',
                      ),
                ),
          ),
          isTrue,
          reason: '$file：没有步骤上传 $artifact，有的是 $uploads',
        );
      }
    }
  });

  jobs.forEach((String platform, String file) {
    test('$platform：只在非 push 的发版里转正，编译与它二选一', () {
      final List<YamlMap> steps = workflowSteps(
        file,
        platform == 'android' ? 'build' : platform,
      ).toList();
      final int at = steps.indexWhere((YamlMap s) => s['id'] == 'promote');
      expect(at, greaterThan(0));
      final YamlMap promote = steps[at];
      expect(promote['if'], contains("github.event_name != 'push'"));
      expect(
        promote['run'],
        contains('tool/release_promote.py $platform --version'),
      );
      // 装工具链是所有编译步骤的根：它跳过，依赖它的整串就不跑。
      final int flutter = steps.indexWhere(
        (YamlMap s) => s['uses'] == './.github/actions/setup-fushi-flutter',
      );
      if (flutter >= 0) {
        expect(flutter, greaterThan(at));
        expect(
          steps[flutter]['if'],
          contains("steps.promote.outputs.hit != 'true'"),
        );
      }
    });
  });

  test('发包门不看包从哪来：发布与门的 job 里没有转正的条件', () {
    for (final (String file, String job) in <(String, String)>[
      ('release.yml', 'publish-android'),
      ('release.yml', 'mark-publishable'),
      ('release-desktop.yml', 'release-gate'),
      ('release-desktop.yml', 'publish'),
      ('release-desktop.yml', 'testflight'),
    ]) {
      expect(workflowJob(file, job).span.text, isNot(contains('promote')));
    }
  });

  test('桌面构建先和同一提交的 release.yml 对齐，让开的由 release-follow 接上', () {
    const String desktop = 'release-desktop.yml';
    expect(
      workflowSteps(desktop, 'admission').map((YamlMap s) => s['run']),
      contains('python3 tool/release_admission.py admit'),
    );
    for (final String job in <String>[
      'windows',
      'macos',
      'ios',
      'flatpak-baseapp',
    ]) {
      expect(
        (workflowYaml(desktop)['jobs'] as YamlMap)[job]['needs'],
        'admission',
        reason: job,
      );
    }
    final YamlMap on =
        workflowYaml('release-follow.yml')['on']['workflow_run'] as YamlMap;
    expect(on['workflows'], <String>[
      workflowYaml('release.yml')['name'] as String,
    ]);
    expect(on['types'], <String>['in_progress', 'completed']);
    expect(
      workflowSteps(
        'release-follow.yml',
        'follow',
      ).map((YamlMap s) => s['run']),
      contains('python3 tool/release_admission.py follow'),
    );
    // 只认本仓库 develop 的 push：workflow_run 拿的是可写令牌。
    expect(
      ciConditionConjuncts(
        workflowJob('release-follow.yml', 'follow')['if'] as String,
      ),
      containsAll(<String>[
        "github.event.workflow_run.event == 'push'",
        "github.event.workflow_run.head_branch == 'develop'",
        'github.event.workflow_run.head_repository.full_name == github.repository',
      ]),
    );
  });

  test('平时合入只编 arm64；另两种 ABI 只在发版时编，各占一台，少一个不发', () {
    final YamlMap build =
        (workflowYaml('release.yml')['jobs'] as YamlMap)['build'] as YamlMap;
    expect(
      build['strategy']['matrix']['part'],
      r"${{ fromJSON((github.event_name == 'push' || github.event.inputs.channel == 'debug') "
      """&& '["combined"]' || '["combined", "armeabi-v7a", "x86_64"]') }}""",
    );
    expect(build['with']['part'], r'${{ matrix.part }}');
    final List<YamlMap> steps = workflowDirectSteps(
      'release.yml',
      'publish-android',
    );
    final int check = steps.stepIndex('Gather the APKs of all three ABIs');
    expect(
      steps[check]['run'],
      contains('for abi in arm64-v8a armeabi-v7a x86_64; do'),
    );
    expect(
      check,
      lessThan(steps.stepIndex('Upload APKs to GitHub Release event')),
    );
  });

  test('没有证书就不转正 Windows：换名后主程序补不上签名', () {
    final YamlMap promote = workflowSteps(
      'release-desktop.yml',
      'windows',
    ).firstWhere((YamlMap s) => s['id'] == 'promote');
    expect(promote['env']['CAN_SIGN'], r"${{ secrets.CERTUM_OTP_URI != '' }}");
    expect(promote['run'], contains(r'if [ "$CAN_SIGN" != true ]; then'));
  });

  test('手动发版的 run 名是 tool/ci_queue.mjs 认的那个', () {
    for (final String file in <String>['release.yml', 'release-desktop.yml']) {
      expect(
        workflowYaml(file)['run-name'],
        allOf(
          contains("format('Release {0}', github.event.inputs.channel)"),
          contains("github.event.inputs.build_only != 'true'"),
        ),
      );
    }
    expect(
      File('../tool/ci_queue.mjs').readAsStringSync(),
      contains(r'/^Release (beta|formal)$/'),
    );
  });
}
