// tests-for-changes: .github/workflows/release.yml tool/release_shard_*
// 发包全量里，自己的机器跑绿并由主人电脑签了名的单测分片可以不再跑（拍板
// infra-release-assist-trust = b，docs/agent/ci.md「发包全量的签名分片」）。验签本身的反例在
// tool/release_shard_sign.test.mjs；这里钉接线：谁的代码在验、用谁的公钥、失败时跑什么。
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../helpers/workflow_yaml.dart';

void main() {
  final YamlMap jobs = workflowYaml('release.yml')['jobs'] as YamlMap;
  final YamlMap pick = jobs['suite-timings-pick'] as YamlMap;
  final List<YamlMap> steps = (pick['steps'] as YamlList).cast<YamlMap>();
  YamlMap step(String id) => steps.singleWhere((YamlMap s) => s['id'] == id);

  test('验签代码与公钥只从 develop 的检出读，只管 develop 的 push', () {
    final YamlMap trusted = step('trusted');
    final YamlMap inputs = trusted['with'] as YamlMap;
    expect('${trusted['uses']}', startsWith('actions/checkout@'));
    expect(inputs['ref'], 'refs/heads/develop');
    expect(inputs['path'], '.trusted');
    expect(inputs['persist-credentials'], isFalse);
    expect(
      const LineSplitter().convert('${inputs['sparse-checkout']}'),
      containsAll(<String>[
        'fushi/tool/',
        'tool/release_shard_sign.mjs',
        'tool/release_shard_key.pub',
      ]),
    );
    expect(
      trusted['if'],
      allOf(
        contains("github.event_name == 'push'"),
        contains("github.ref == 'refs/heads/develop'"),
      ),
    );
    // 后面几步一步接一步，没有别的入口。
    expect(
      step('claims')['if'],
      contains("steps.trusted.outcome == 'success'"),
    );
    expect(
      step('dart')['if'],
      contains("steps.claims.outputs.found == 'true'"),
    );
    expect(step('signed')['if'], contains("steps.dart.outcome == 'success'"));
    final List<String> runs = <String>[
      for (final YamlMap s in steps)
        if ('${s['run']}'.contains('release_shard_sign')) '${s['run']}',
    ];
    expect(runs, hasLength(2));
    expect(
      runs,
      everyElement(startsWith('node .trusted/tool/release_shard_sign.mjs ')),
    );
  });

  test('哪一步失败或超时都不拖垮 job：照跑全部', () {
    num minutes = 0;
    for (final String id in <String>['trusted', 'claims', 'dart', 'signed']) {
      expect(step(id)['continue-on-error'], isTrue, reason: id);
      minutes += step(id)['timeout-minutes'] as num;
    }
    expect(minutes, lessThan(pick['timeout-minutes'] as num));
    // 没有输出 = 整张矩阵与 pick 选的表。
    final YamlMap outputs = pick['outputs'] as YamlMap;
    expect(outputs['parts'], r'${{ steps.signed.outputs.parts }}');
    expect(
      outputs['artifact'],
      r'${{ steps.signed.outputs.artifact || steps.pick.outputs.artifact }}',
    );
    final YamlMap tests = jobs['tests'] as YamlMap;
    final String matrix = '${tests['strategy']['matrix']['part']}';
    final List<Object?> all =
        jsonDecode(
              RegExp(
                r"outputs\.parts \|\| '(\[.*?\])'\)",
              ).firstMatch(matrix)!.group(1)!,
            )
            as List<Object?>;
    final int units = all
        .where((Object? p) => int.tryParse('$p') != null)
        .length;
    expect(all, <String>[
      'checks',
      'packages-largest',
      'packages-second',
      'packages-rest',
      for (int i = 0; i < units; i++) '$i',
    ]);
    expect(step('signed')['run'], contains(' --total=$units '));
    expect(
      tests.toString(),
      contains('--file-shard=\${{ matrix.part }}/$units '),
    );
  });

  test('验签的 job 与跑测试的 job 都没有写权限', () {
    for (final String job in <String>['suite-timings-pick', 'tests']) {
      expect(
        ((jobs[job] as YamlMap)['permissions'] as YamlMap).values.toSet(),
        <String>{'read'},
        reason: job,
      );
    }
  });

  test('一片单测都不剩时没有耗时可合，那个 job 不跑', () {
    expect(
      (jobs['suite-timings'] as YamlMap)['if'],
      contains("needs.suite-timings-pick.outputs.units != 'none'"),
    );
  });

  test('没有哪条 workflow 签名；私钥不经 secrets', () {
    for (final String path in ciYamlFiles()) {
      final String text = ciYamlFile(path).readAsStringSync();
      expect(
        RegExp(r'release_shard_sign\.mjs (?!claims|verify)').hasMatch(text),
        isFalse,
        reason: path,
      );
      expect(text, isNot(contains('RELEASE_SHARD')), reason: path);
    }
  });

  test('公钥（有的话）是一行合法的公钥', () {
    final File file = File('../tool/release_shard_key.pub');
    if (!file.existsSync()) return; // 还没启用：全部在 GitHub 跑。
    expect(
      file.readAsStringSync().trim(),
      matches(RegExp(r'^ed25519 [A-Za-z0-9+/]{43}=$')),
    );
  });
}
