import 'dart:io';

import 'package:fushi_lints/src/gate/base_ledger.dart';
import 'package:fushi_lints/src/gate/ledger_ratchet.dart';
import 'package:fushi_lints/src/gate/repo_checks.dart';
import 'package:fushi_lints/src/gate/sentinel_probe.dart';
import 'package:fushi_lints/src/gate/suppressions.dart';
import 'package:fushi_lints/src/ledger/ledgers.dart';
import 'package:fushi_lints/src/ledger/snapshot.dart';
import 'package:fushi_lints/src/ratchet.dart';
import 'package:fushi_lints/src/rules.dart';
import 'package:path/path.dart' as p;

const String _usage = '''
fushi_lints 的门：确认规则真的在跑、放行只走账本、账本只减不增。

  dart run packages/fushi_lints/tool/gate.dart --base=<提交> [选项]

  --base=<提交>     拿规则的账和这个提交里的那一份比，放宽了就红（CI 传 PR 的 base）
  --no-base         明说这次不做跨提交比较（没有基线可比的场合；CI 不用）
  --list-mounts     只打印挂了插件的包目录（每行一个）后退出
  --no-sentinel     跳过哨兵（不起分析服务器，只做静态检查）
  --only=<包目录>   哨兵只跑这个挂载点（可重复；给了不是挂载点的目录就红）
  --timeout-min=<N> 哨兵每一次运行的上限，默认 20

--base 与 --no-base 必须给一个：不比较不等于没放宽，不许靠漏传参数跳过。

检查项（任何一项不过都非零退出）：
  1. 账本结构：规则与账一一对应；豁免的文件存在、在作用域内、额度为正、有理由、
     kind 归规则管、不重复；不计数的位置存在；
  2. 放行只走账本：作用域内的源文件里没有能压掉插件诊断的 ignore 注释；挂载点的
     analysis_options.yaml 没有关规则 / 改严重度 / include 仓库内文件；
  3. 规则作用域内的文件都落在挂了插件的包里，没被嵌套 analysis_options /
     pubspec 或未登记的 exclude 挡在分析器之外；声明管全部挂载点的账本
     （coversEveryMount），作用域与真实挂载点一一对应；
  4. 只减不增：账本（lib/src/ledger/）能脱离依赖单独求值；相对 --base，豁免总额
     不变大、管的 kind 不变少、作用域不收窄、不把已有文件划成不计数；
  5. 哨兵：对每个挂载点的探针文件跑 tool/run_rules.dart（一次进程，CI 的 analyze
     就是它给的规则诊断），断言插件报回的路径换算、注册表与当前源码一致，每条该
     生效的规则都自己报了「在跑」；再对其中一个探针跑 dart analyze，确认分析服务器
     也装得上这份插件。
''';

Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.write(_usage);
    return;
  }
  final Directory repoRoot = _repoRoot();
  final List<RatchetedRule> rules = fushiRules();
  final List<RuleLedger> ledgers = fushiLedgers();

  final MountSurvey survey = surveyMounts(repoRoot, rules);
  if (args.contains('--list-mounts')) {
    survey.mountDirs.forEach(stdout.writeln);
    return;
  }

  final String? base = _option(args, '--base');
  final bool hasBase = base != null && base.isNotEmpty;
  final bool noBase = args.contains('--no-base');
  if (hasBase == noBase) {
    stderr.writeln('fushi_lints gate: --base=<提交> 与 --no-base 必须给且只给一个\n');
    stderr.write(_usage);
    exitCode = 64;
    return;
  }

  final List<String> problems = <String>[
    ...tableProblems(repoRoot, rules, ledgers),
    ...survey.problems,
    ...everyMountScopeProblems(survey.mounted, ledgers),
  ];

  final Set<String> codeNames = pluginCodeNames(rules);
  final Set<String> ignorableTypes = pluginIgnorableTypes(rules);
  for (final String file in survey.analyzed) {
    problems.addAll(
      suppressionProblems(
        file,
        File(_absolute(repoRoot, file)).readAsStringSync(),
        codeNames: codeNames,
        ignorableTypes: ignorableTypes,
      ),
    );
  }
  stdout.writeln('suppressions: scanned ${survey.analyzed.length} file(s)');

  final LedgerSnapshot head = snapshotOf(ledgers);
  try {
    if (encodeSnapshot(isolatedLedger(repoRoot)) != encodeSnapshot(head)) {
      problems.add('$dumpScript 打出来的账与插件实际用的账不一致');
    }
    if (hasBase) {
      final LedgerSnapshot? before = ledgerAt(repoRoot, base);
      if (before == null) {
        stdout.writeln('ledger: $base 里还没有 $pluginDir，无基线可比（规则首次入库）');
      } else {
        final List<String> loosenings = ledgerLoosenings(
          base: before,
          head: head,
          existedInBase: (String path) =>
              _git(repoRoot, <String>['cat-file', '-e', '$base:$path']),
          existsInHead: (String path) =>
              FileSystemEntity.typeSync(_absolute(repoRoot, path)) !=
              FileSystemEntityType.notFound,
        );
        problems.addAll(<String>[
          for (final String loosening in loosenings)
            '规则放行面只减不增（相对 $base）—— $loosening。新违规要改掉，不是放宽'
                '规则；确实要放宽是拍板事项',
        ]);
      }
    }
  } on LedgerUnavailable catch (e) {
    problems.add(e.message);
  }

  if (!args.contains('--no-sentinel')) {
    final int minutes = int.parse(_option(args, '--timeout-min') ?? '20');
    final List<String> registered = <String>[
      for (final RatchetedRule r in rules) r.name,
    ];
    final List<String> only = _options(args, '--only');
    for (final String dir in only) {
      if (!survey.mountDirs.contains(dir)) {
        problems.add('--only=$dir: 不是挂了 $pluginName 的包');
      }
    }
    final List<MountProbe> selected = <MountProbe>[
      for (final MountProbe probe in survey.probes)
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
      'probe(s) in ${watch.elapsed.inSeconds}s',
    );
    problems.addAll(failures);
  }

  if (problems.isEmpty) {
    stdout.writeln(
      'fushi_lints gate: ok — ${rules.length} rules, '
      '${survey.mountDirs.length} mounts'
      '${hasBase ? ', ledger compared with $base' : ', NOT compared with a base'}',
    );
    return;
  }
  stderr.writeln('fushi_lints gate: ${problems.length} problem(s)');
  for (final String problem in problems) {
    stderr.writeln('- $problem');
  }
  exitCode = 1;
}

bool _git(Directory repoRoot, List<String> args) =>
    Process.runSync('git', args, workingDirectory: repoRoot.path).exitCode == 0;

String _absolute(Directory repoRoot, String repoPath) =>
    p.joinAll(<String>[repoRoot.path, ...repoPath.split('/')]);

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
