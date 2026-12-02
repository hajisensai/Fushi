import 'dart:io';

import 'package:fushi_lints/src/gate/repo_checks.dart';
import 'package:fushi_lints/src/gate/suppressions.dart';
import 'package:fushi_lints/src/ledger/ledgers.dart';
import 'package:fushi_lints/src/ledger/seek_target_projection.dart';
import 'package:fushi_lints/src/ratchet.dart';
import 'package:fushi_lints/src/rules.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// 真实仓库上的静态校验。同一批检查也在 `tool/gate.dart` 里跑（CI 每条 PR 都跑，
/// 不看 packages/ 有没有改动）；这里是给改规则的人一个随包测试就能看到的入口。
/// 跨提交的「只减不增」与哨兵要起子进程，只在门里跑。
void main() {
  // 包测试从 packages/fushi_lints 跑，仓库根在两级之上。
  final Directory repoRoot = Directory.current.parent.parent;
  final List<RatchetedRule> rules = fushiRules();

  test('从包根跑', () {
    expect(
      File(p.join(repoRoot.path, 'fushi', 'pubspec.yaml')).existsSync(),
      isTrue,
      reason: '请从 packages/fushi_lints 包根跑测试',
    );
  });

  test('账本：规则与账一一对应，豁免的文件存在、在作用域内、kind 归规则管、带理由、不重复', () {
    final List<String> problems = tableProblems(
      repoRoot,
      rules,
      fushiLedgers(),
    );
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  final MountSurvey survey = surveyMounts(repoRoot, rules);

  test('规则作用域内的文件都落在挂了插件的包里，没被挡在分析器之外，配置里没关规则', () {
    expect(survey.problems, isEmpty, reason: survey.problems.join('\n'));
    expect(
      survey.mountDirs,
      containsAll(<String>['fushi', 'packages/fushi_engine']),
    );
  });

  test('声明管全部挂载点的账本，作用域与各包 analysis_options.yaml 的真实挂载一致', () {
    expect(
      fushiLedgers().where((RuleLedger l) => l.coversEveryMount),
      isNotEmpty,
      reason: 'fushi_import_section_order 应声明 coversEveryMount',
    );
    final List<String> problems = everyMountScopeProblems(
      survey.mounted,
      fushiLedgers(),
    );
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('作用域内的源文件里没有能压掉插件诊断的 ignore 注释', () {
    final Set<String> codeNames = pluginCodeNames(rules);
    final Set<String> ignorableTypes = pluginIgnorableTypes(rules);
    expect(survey.analyzed.length, greaterThan(1000), reason: '没扫到文件，枚举坏了');
    final List<String> problems = <String>[
      for (final String file in survey.analyzed)
        ...suppressionProblems(
          file,
          File(p.joinAll(<String>[repoRoot.path, ...file.split('/')]))
              .readAsStringSync(),
          codeNames: codeNames,
          ignorableTypes: ignorableTypes,
        ),
    ];
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  // `@seekTarget` 声明在 fushi_core：依赖它的包都看得到在途目标、都可能写出目标投影，
  // 投影检查（fushi_seek_target_projection）的作用域必须盖住它们——跟着标记走，不跟着
  // 某条规则的播放路径作用域走。新包依赖闭包里有了 fushi_core（直接，或经 fushi_audio
  // 一类工作区包间接）却没挂插件，这里红。
  test('依赖 fushi_core 的包都在 fushi_seek_target_projection 的作用域里', () {
    final List<String> dependents = <String>[
      for (final String dir in <String>[
        'fushi',
        for (final FileSystemEntity e in Directory(
          p.join(repoRoot.path, 'packages'),
        ).listSync())
          if (e is Directory) 'packages/${p.basename(e.path)}',
      ])
        if (dir != 'packages/fushi_core' &&
            dir != 'packages/fushi_lints' &&
            _seesFushiCore(repoRoot, dir))
          dir,
    ];
    expect(dependents, containsAll(<String>['fushi', 'packages/fushi_audio']));
    final List<String> uncovered = <String>[
      for (final String dir in dependents)
        if (!SeekTargetProjection.ledger.appliesTo('$dir/lib/x.dart')) dir,
    ];
    expect(uncovered, isEmpty, reason: uncovered.join('\n'));
  });
}

/// [repoRoot] 下的目录 [dir]（`fushi` 或 `packages/<名字>`）的依赖闭包里有
/// fushi_core：自己的 dependencies / dev_dependencies 直接声明了它，或经工作区包
/// （`packages/<名字>`）的 dependencies 间接依赖它——只经 fushi_audio 看到
/// `AudioSeekInFlight` 的包也算。
bool _seesFushiCore(Directory repoRoot, String dir) {
  Set<String> depsOf(String dir, {required bool withDev}) {
    final File pubspec = File(
      p.joinAll(<String>[repoRoot.path, ...dir.split('/'), 'pubspec.yaml']),
    );
    if (!pubspec.existsSync()) return const <String>{};
    final Object? doc = loadYaml(pubspec.readAsStringSync());
    if (doc is! YamlMap) return const <String>{};
    return <String>{
      for (final String section in <String>[
        'dependencies',
        if (withDev) 'dev_dependencies',
      ])
        if (doc[section] case final YamlMap deps)
          for (final Object? name in deps.keys) '$name',
    };
  }

  final Set<String> visited = <String>{};
  bool reaches(Set<String> deps) => deps.any(
    (String name) =>
        name == 'fushi_core' ||
        (visited.add(name) &&
            reaches(depsOf('packages/$name', withDev: false))),
  );
  return reaches(depsOf(dir, withDev: true));
}
