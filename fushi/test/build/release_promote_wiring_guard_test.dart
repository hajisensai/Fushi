import 'dart:io';

import 'package:test/test.dart';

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

  /// (workflow, job 名, artifact 名)，取自脚本的 EVERYWHERE / PUSH / BETA。
  final List<(String, String, List<String>)> sources =
      RegExp(
        r'Source\((DESKTOP|"[^"]+"), "([^"]+)",\s+\(([^)]*)\)\)',
      ).allMatches(script).map((RegExpMatch m) {
        return (
          m[1] == 'DESKTOP' ? 'release-desktop.yml' : m[1]!.replaceAll('"', ''),
          m[2]!,
          RegExp(
            '"([^"]+)"',
          ).allMatches(m[3]!).map((RegExpMatch m) => m[1]!).toList(),
        );
      }).toList();

  test('脚本认的每个 job 与 artifact 在 workflow 里都有', () {
    // 桌面四个、push 的安卓、测试版的三个 ABI。
    expect(sources, hasLength(8));
    for (final (String file, String name, List<String> artifacts) in sources) {
      final YamlMap all = workflowYaml(file)['jobs'] as YamlMap;
      final List<String> parts = name.split(' / ');
      final String id = parts.first.split(' ').first;
      final YamlMap? job = all[id] as YamlMap?;
      expect(job, isNotNull, reason: '$file 没有 job ${parts.first}');
      expect(job!['name'], isNull, reason: '$file/$name：改了显示名脚本就认不出');
      // 矩阵 job 的显示名带着取值：build (x86_64)。
      final String? part = RegExp(r'\((.+)\)').firstMatch(parts.first)?[1];
      if (job['strategy'] == null) {
        expect(part, isNull, reason: '$file/$name');
      } else {
        expect(job['strategy']['matrix']['part'], contains('"$part"'));
      }
      final YamlMap called =
          workflowYaml((job['uses'] as String).split('/').last)['jobs']
              as YamlMap;
      expect(called.containsKey(parts.last), isTrue, reason: name);
      expect((called[parts.last] as YamlMap)['name'], isNull, reason: name);

      final List<String> uploads = <String>[
        for (final YamlMap step in workflowSteps(file, id))
          if ((step['uses'] as String? ?? '').startsWith(
            'actions/upload-artifact@',
          ))
            ((step['with'] as YamlMap)['name'] as String).replaceFirst(
              r"${{ inputs.part != 'combined' && format('-{0}', inputs.part) || '' }}",
              part == null || part == 'combined' ? '' : '-$part',
            ),
      ];
      for (final String artifact in artifacts) {
        expect(
          uploads,
          contains(
            artifact
                .replaceFirst(
                  RegExp('^fushi-(debug|beta)-'),
                  r'fushi-${{ steps.channel.outputs.channel }}-',
                )
                .replaceAll('{sha}', r'${{ github.sha }}')
                .replaceAll(
                  '{sequence}',
                  r'${{ steps.channel.outputs.release_sequence }}',
                ),
          ),
          reason: '$file：没有步骤上传 $artifact',
        );
      }
    }
  });

  test('认测试版靠的名字：发布的 job、触发用的标签、TestFlight 的 job', () {
    for (final (String file, String job) in <(String, String)>[
      ('release.yml', 'publish-android'),
      ('release-desktop.yml', 'publish'),
      ('release-desktop.yml', 'testflight'),
    ]) {
      expect(script, contains('"$job"'));
      expect(workflowJob(file, job)['name'], isNull);
    }
    expect(script, contains('("develop", f"ship-{sha[:12]}")'));
    expect(
      File('tool/cloud_release.dart').readAsStringSync(),
      allOf(
        contains("const String _kShip = 'ship-';"),
        contains("'release.yml': 'publish-android',"),
        contains("'release-desktop.yml': 'publish',"),
        contains(r"'$_kShip${sha.substring(0, 12)}'"),
      ),
    );
  });

  test('测试版的包留得比试用期久', () {
    for (final (String file, String job) in <(String, String)>[
      ('release.yml', 'build'),
      for (final String platform in <String>[
        'windows',
        'macos',
        'ios',
        'linux',
      ])
        ('release-desktop.yml', platform),
    ]) {
      final Iterable<YamlMap> packages = workflowSteps(file, job)
          .where((YamlMap s) => s.containsKey('with'))
          .map((YamlMap s) => s['with'] as YamlMap)
          .where(
            (YamlMap w) => RegExp(
              '^(desktop-artifacts-|fushi-.*-apk-)',
            ).hasMatch('${w['name']}'),
          );
      expect(packages, hasLength(1), reason: '$file/$job');
      expect(
        packages.single['retention-days'],
        allOf(contains("channel == 'beta'"), contains('&& 30 ||')),
        reason: '$file/$job',
      );
    }
  });

  test('TestFlight 已经有这个构建号：不再签、不再传，别的判断不变', () {
    final YamlMap signing = workflowSteps(
      'release-desktop.yml',
      'ios',
    ).firstWhere((YamlMap s) => s['id'] == 'signing');
    expect(
      signing['env']['ON_TESTFLIGHT'],
      r'${{ steps.promote.outputs.testflight }}',
    );
    expect(signing['run'], contains(r'&& [ "${ON_TESTFLIGHT:-}" != true ]'));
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
        contains(
          'tool/release_promote.py '
          '${platform == 'android' ? r'"$PLATFORM"' : platform} --version',
        ),
      );
      if (platform == 'android') {
        expect(
          promote['env']['PLATFORM'],
          r"android${{ inputs.part != 'combined' && format('-{0}', inputs.part) || '' }}",
        );
        expect(promote['if'], isNot(contains('inputs.part')));
      }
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
