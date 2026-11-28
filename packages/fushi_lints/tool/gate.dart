import 'dart:io';

import 'package:fushi_lints/src/gate/budget.dart';
import 'package:fushi_lints/src/gate/repo_checks.dart';
import 'package:fushi_lints/src/gate/sentinel_probe.dart';
import 'package:fushi_lints/src/ratchet.dart';
import 'package:fushi_lints/src/rules.dart';
import 'package:path/path.dart' as p;

const String _usage = '''
fushi_lints 的门：确认规则真的在跑、豁免只减不增。

  dart run packages/fushi_lints/tool/gate.dart [选项]

  --base=<提交>     拿额度账本和这个提交里的那一份比，涨了就红（CI 传 PR 的 base）
  --write-budget    按规则源码里的豁免表重写 allowance_budget.json 后退出
  --list-mounts     只打印挂了插件的包目录（每行一个）后退出
  --no-sentinel     跳过哨兵（不起分析服务器，只做结构检查）
  --only=<包目录>   哨兵只跑这个挂载点（可重复；给了不是挂载点的目录就红）
  --timeout-min=<N> 哨兵那一次 analyze 的上限，默认 20

检查项（任何一项不过都非零退出）：
  1. 豁免表结构：文件存在、在作用域内、额度为正、有理由、kind 归规则管、不重复；
  2. 额度账本与规则源码一致；给了 --base 时，全仓豁免总额不比基线大；
  3. 规则作用域内的文件都落在挂了插件的包里，没被嵌套 analysis_options 或
     exclude 挡在分析器之外；
  4. 哨兵：对每个挂载点的一个探针文件跑 dart analyze（一次进程），断言插件报回
     的路径换算、生效规则、注册表与当前源码一致。
''';

Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.write(_usage);
    return;
  }
  final Directory repoRoot = _repoRoot();
  final List<RatchetedRule> rules = fushiRules();
  final File budgetFile = File(p.join(repoRoot.path, budgetPath));
  final String budgetText = encodeBudget(budgetOf(rules));

  if (args.contains('--write-budget')) {
    budgetFile.writeAsStringSync(budgetText);
    stdout.writeln('wrote $budgetPath');
    return;
  }

  final List<MountProbe> probes = <MountProbe>[];
  final List<String> problems = <String>[
    ...tableProblems(repoRoot, rules),
    ...mountProblems(repoRoot, rules, probes: probes),
  ];
  if (args.contains('--list-mounts')) {
    for (final MountProbe probe in probes) {
      stdout.writeln(probe.mount.dir);
    }
    return;
  }

  final String committed = budgetFile.existsSync()
      ? budgetFile.readAsStringSync().replaceAll('\r\n', '\n')
      : '';
  if (committed != budgetText) {
    problems.add(
      '$budgetPath 与规则源码里的豁免表不一致：'
      '跑 `dart run packages/fushi_lints/tool/gate.dart --write-budget` 并提交',
    );
  }
  final String? base = _option(args, '--base');
  if (base != null && base.isNotEmpty) {
    problems.addAll(_budgetAgainst(repoRoot, base, budgetOf(rules)));
  }

  if (!args.contains('--no-sentinel')) {
    final int minutes = int.parse(_option(args, '--timeout-min') ?? '20');
    final List<String> registered = <String>[
      for (final RatchetedRule r in rules) r.name,
    ];
    final List<String> only = _options(args, '--only');
    for (final String dir in only) {
      if (!probes.any((MountProbe probe) => probe.mount.dir == dir)) {
        problems.add('--only=$dir: 不是挂了 $pluginName 的包');
      }
    }
    final List<MountProbe> selected = <MountProbe>[
      for (final MountProbe probe in probes)
        if (only.isEmpty || only.contains(probe.mount.dir)) probe,
    ];
    final Stopwatch watch = Stopwatch()..start();
    final List<String> failures = await runSentinel(
      repoRoot,
      selected,
      registered,
      timeout: Duration(minutes: minutes),
    );
    for (final MountProbe probe in selected) {
      stdout.writeln(
        'sentinel ${probe.mount.dir}: ${probe.file} '
        '[${probe.applies.join(', ')}]',
      );
    }
    stdout.writeln(
      'sentinel ${failures.isEmpty ? 'ok' : 'FAIL'}: ${selected.length} '
      'mount(s) in ${watch.elapsed.inSeconds}s',
    );
    problems.addAll(failures);
  }

  if (problems.isEmpty) {
    stdout.writeln(
      'fushi_lints gate: ok — ${rules.length} rules, ${probes.length} mounts'
      '${base == null || base.isEmpty ? '' : ', budget compared with $base'}',
    );
    return;
  }
  stderr.writeln('fushi_lints gate: ${problems.length} problem(s)');
  for (final String problem in problems) {
    stderr.writeln('- $problem');
  }
  exitCode = 1;
}

/// 本脚本在 `<仓库>/packages/fushi_lints/tool/` 下，仓库根在三级之上。
Directory _repoRoot() {
  final Directory root = Directory(
    p.normalize(p.join(p.dirname(Platform.script.toFilePath()), '../../..')),
  );
  if (!File(p.join(root.path, 'fushi', 'pubspec.yaml')).existsSync()) {
    throw StateError('repo root not found from ${Platform.script}');
  }
  return root;
}

List<String> _options(List<String> args, String name) => <String>[
  for (final String arg in args)
    if (arg.startsWith('$name=')) arg.substring(name.length + 1),
];

String? _option(List<String> args, String name) =>
    _options(args, name).firstOrNull;

/// 拿 [head] 和提交 [base] 里的额度账本比。基线提交不在本地（浅克隆）算不通过：
/// 比不了不等于没涨。基线里还没有账本（引入这道门的那一次）则无可比较。
List<String> _budgetAgainst(Directory repoRoot, String base, Budget head) {
  final ProcessResult commit = Process.runSync('git', <String>[
    'cat-file',
    '-e',
    '$base^{commit}',
  ], workingDirectory: repoRoot.path);
  if (commit.exitCode != 0) {
    return <String>['--base=$base: 本地没有这个提交，无法比较豁免额度（需要完整历史）'];
  }
  final ProcessResult show = Process.runSync('git', <String>[
    'show',
    '$base:$budgetPath',
  ], workingDirectory: repoRoot.path);
  if (show.exitCode != 0) {
    stdout.writeln('budget: $base 里还没有 $budgetPath，无基线可比（账本首次入库）');
    return <String>[];
  }
  final List<String> increases = budgetIncreases(
    base: decodeBudget('${show.stdout}'),
    head: head,
  );
  return <String>[
    for (final String increase in increases)
      '豁免额度只减不增（相对 $base）—— $increase。新违规要改掉，不是加豁免',
  ];
}
