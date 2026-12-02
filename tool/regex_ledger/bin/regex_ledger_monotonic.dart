// 正则抠 Dart 源码守卫的账本与豁免表相对基线只随判据改动而升（规则见
// fushi/tool/test_flow/regex_ledger_monotonic.dart；本包只为在不装 Flutter 的全历史 job 里
// 解析出 analyzer）。
//
//   dart tool/regex_ledger/bin/regex_ledger_monotonic.dart <基线提交>
//
// 基线：PR 传 base 分支的提交（github.event.pull_request.base.sha），推 develop / main
// 传推送前的尖端（github.event.before），本机 pre_push_check 传与上游的 merge-base。实际
// 比较点取 `git merge-base <基线> HEAD`：PR 的 HEAD 是合并提交，比的就是 PR 带来的改动；
// push 比的是 before..after（强推时退回两者的共同祖先）。
//
// 比的是提交里的版本（`git show <提交>:<路径>`），不读工作树。要全历史：浅克隆、没有
// 基线提交时判红并说怎么补，不放行。
import 'dart:convert';
import 'dart:io';

import '../../../fushi/tool/test_flow/regex_ledger_monotonic.dart';

void main(List<String> args) {
  if (args.length != 1 || args.single.trim().isEmpty) {
    _fail(
      '用法：dart tool/regex_ledger/bin/regex_ledger_monotonic.dart <基线提交>'
      '（CI：PR 的 base.sha / push 的 before；本机：与上游的 merge-base）',
    );
  }
  final String requested = args.single.trim();
  if (RegExp(r'^0+$').hasMatch(requested)) {
    _fail(
      '基线是全 0（新建分支的第一次推送）：没有可比的基线，不放行。'
      '先把分支推上去、再走 PR，或给出一个真实的基线提交。',
    );
  }
  final String root = _git(<String>['rev-parse', '--show-toplevel']).trim();
  final ProcessResult known = _run(<String>[
    'cat-file',
    '-e',
    '$requested^{commit}',
  ], root);
  final ProcessResult mb = known.exitCode == 0
      ? _run(<String>['merge-base', requested, 'HEAD'], root)
      : known;
  if (mb.exitCode != 0) {
    _fail(
      '拿不到基线 $requested 与 HEAD 的共同祖先（${'${mb.stderr}'.trim()}）。'
      '这道检查要全历史：先 `git fetch origin develop`；浅克隆先补全历史'
      '（CI 的 checkout 要 fetch-depth: 0）。',
    );
  }
  final String base = '${mb.stdout}'.trim();

  String? at(String rev, String path) {
    final ProcessResult r = _run(<String>['show', '$rev:$path'], root);
    return r.exitCode == 0 ? '${r.stdout}' : null;
  }

  final ProcessResult diff = _run(<String>[
    'diff',
    '--quiet',
    base,
    'HEAD',
    '--',
    ...judgeFiles,
  ], root);
  if (diff.exitCode > 1) _fail('git diff 失败：${diff.stderr}');
  final bool judgeChanged = diff.exitCode == 1;
  final String? headLedger = at('HEAD', ledgerFile);
  final String? headGuard = at('HEAD', guardFile);
  if (headLedger == null || headGuard == null) {
    _fail(
      'HEAD 上找不到 $ledgerFile 或 $guardFile：路径改了就把 fushi/tool/test_flow/regex_ledger_monotonic.dart 一起改',
    );
  }
  final List<String> problems = monotonicProblems(
    baseLedger: at(base, ledgerFile),
    headLedger: headLedger,
    baseGuard: at(base, guardFile),
    headGuard: headGuard,
    judgeChanged: judgeChanged,
  );
  final String range = '${base.substring(0, 10)}..HEAD';
  if (problems.isNotEmpty) {
    stderr.writeln('regex_ledger_monotonic：$range 里有 ${problems.length} 处上调');
    problems.forEach(stderr.writeln);
    exit(1);
  }
  stdout.writeln(
    judgeChanged
        ? 'regex_ledger_monotonic：$range 判据改了，账本 / 豁免表随之上调放行'
        : 'regex_ledger_monotonic：$range 账本 / 豁免表没有上调',
  );
}

// 表里有中文：按 UTF-8 读 git 的输出，不用系统代码页（Windows 上是 GBK 一类，读坏了
// 语法树取不到条目，两边都成空表、上调就漏过去）。
ProcessResult _run(List<String> args, String root) => Process.runSync(
  'git',
  args,
  workingDirectory: root,
  stdoutEncoding: utf8,
  stderrEncoding: utf8,
);

String _git(List<String> args) {
  final ProcessResult r = Process.runSync('git', args);
  if (r.exitCode != 0) _fail('git ${args.join(' ')} 失败：${r.stderr}');
  return '${r.stdout}';
}

Never _fail(String message) {
  stderr.writeln('regex_ledger_monotonic：$message');
  exit(2);
}
