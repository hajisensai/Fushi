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

  /// (workflow, job 名, artifact 名)，取自脚本的 SOURCES。
  final List<(String, List<String>, List<String>)> sources =
      RegExp(
        r'Source\((DESKTOP|"[^"]+"), \(([^)]*)\), \(([^)]*)\)\)',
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
    expect(sources, hasLength(6));
    for (final (String file, List<String> names, List<String> artifacts)
        in sources) {
      final YamlMap all = workflowYaml(file)['jobs'] as YamlMap;
      for (final String name in names) {
        final List<String> parts = name.split(' / ');
        final YamlMap? job = all[parts.first] as YamlMap?;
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
      final YamlMap producer = all[names.first.split(' / ').first] as YamlMap;
      final List<String> uploads = <String>[
        for (final YamlMap step in workflowSteps(
          file,
          names.first.split(' / ').first,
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
                name == artifact.replaceAll('{sha}', r'${{ github.sha }}') ||
                name ==
                    artifact
                        .replaceFirst(
                          'fushi-debug-',
                          r'fushi-${{ steps.channel.outputs.channel }}-',
                        )
                        .replaceAll('{sha}', r'${{ github.sha }}'),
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

  test('桌面与候选构建都先和同一提交的 release.yml 对齐', () {
    for (final (String file, List<String> first) in <(String, List<String>)>[
      (
        'release-desktop.yml',
        <String>['windows', 'macos', 'ios', 'flatpak-baseapp'],
      ),
      ('android-candidates.yml', <String>['build']),
    ]) {
      expect(
        workflowSteps(file, 'admission').map((YamlMap s) => s['run']),
        contains(startsWith('python3 tool/release_admission.py')),
      );
      for (final String job in first) {
        expect(
          (workflowYaml(file)['jobs'] as YamlMap)[job]['needs'],
          'admission',
          reason: job,
        );
      }
    }
  });
}
