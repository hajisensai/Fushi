import 'dart:io';

import 'package:path/path.dart' as p;

import '../ledger/snapshot.dart';

/// 账本源码目录与打印脚本（仓库相对）。门求「某个提交的账」只需要这两样。
const String ledgerDir = 'packages/fushi_lints/lib/src/ledger';
const String dumpScript = 'packages/fushi_lints/tool/dump_ledger.dart';
const String _packageRoot = 'packages/fushi_lints';

/// 求不出账本（基线不在本地、脚本跑不起来、输出读不懂）。门把它当成不通过：
/// 比不了不等于没放宽。
final class LedgerUnavailable implements Exception {
  const LedgerUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 提交 [commit] 里的账本摘要；那个提交里还没有 fushi_lints 这个包（引入它的
/// 那一次）返回 null——无基线可比。
///
/// 做法：把 [commit] 里的 [ledgerDir] 与 [dumpScript] 原样取到临时目录，不带任何
/// 依赖地跑一遍。不入库派生的额度文件，也就不存在「两条各自绿的 PR 合并后派生
/// 文件与源码对不上」。
LedgerSnapshot? ledgerAt(Directory repoRoot, String commit) {
  ProcessResult git(List<String> args, {bool binary = false}) =>
      Process.runSync(
        'git',
        args,
        workingDirectory: repoRoot.path,
        stdoutEncoding: binary ? null : systemEncoding,
      );
  if (git(<String>['cat-file', '-e', '$commit^{commit}']).exitCode != 0) {
    throw LedgerUnavailable('--base=$commit: 本地没有这个提交，无法比较规则放行面（需要完整历史）');
  }
  if (git(<String>['cat-file', '-e', '$commit:$_packageRoot/pubspec.yaml'])
          .exitCode !=
      0) {
    return null;
  }
  final ProcessResult listing = git(<String>[
    'ls-tree',
    '-r',
    '--name-only',
    commit,
    '--',
    ledgerDir,
    dumpScript,
  ]);
  final List<String> paths = <String>[
    for (final String line in '${listing.stdout}'.split('\n'))
      if (line.trim().isNotEmpty) line.trim(),
  ];
  if (listing.exitCode != 0 || !paths.contains(dumpScript)) {
    throw LedgerUnavailable(
      '--base=$commit: 基线里有 $_packageRoot 却没有 $dumpScript，求不出基线的账',
    );
  }
  return _dump(<String, List<int>>{
    for (final String path in paths)
      path: () {
        final ProcessResult show = git(<String>[
          'show',
          '$commit:$path',
        ], binary: true);
        if (show.exitCode != 0) {
          throw LedgerUnavailable('git show $commit:$path 失败：${show.stderr}');
        }
        return show.stdout as List<int>;
      }(),
  }, '基线 $commit');
}

/// 把**当前工作树**的账本源码按 [ledgerAt] 同样的方式隔离出来跑一遍。
///
/// 门每次都拿它和进程内算出来的摘要对一次：账本目录一旦依赖了 `package:`，
/// 这里当场跑不起来——否则要等这次改动成了别人的基线才暴露。
LedgerSnapshot isolatedLedger(Directory repoRoot) {
  final Directory dir = Directory(p.join(repoRoot.path, ledgerDir));
  return _dump(<String, List<int>>{
    for (final FileSystemEntity e in dir.listSync(recursive: true))
      if (e is File && e.path.endsWith('.dart'))
        p.relative(e.path, from: repoRoot.path).replaceAll(r'\', '/'): e
            .readAsBytesSync(),
    dumpScript: File(p.join(repoRoot.path, dumpScript)).readAsBytesSync(),
  }, '当前源码')!;
}

LedgerSnapshot? _dump(Map<String, List<int>> files, String what) {
  final Directory temp = Directory.systemTemp.createTempSync('fushi_ledger');
  try {
    files.forEach((String path, List<int> bytes) {
      File(p.joinAll(<String>[temp.path, ...path.split('/')]))
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);
    });
    final ProcessResult run = Process.runSync(
      Platform.resolvedExecutable,
      <String>[p.joinAll(dumpScript.split('/'))],
      workingDirectory: temp.path,
    );
    if (run.exitCode != 0) {
      throw LedgerUnavailable(
        '$what 的账本跑不起来（$ledgerDir 与 $dumpScript 只许用 dart: 库和相对 '
        'import）：\n${'${run.stderr}'.trim()}',
      );
    }
    try {
      return decodeSnapshot('${run.stdout}');
    } on FormatException catch (e) {
      throw LedgerUnavailable('$what 的账本输出读不懂：${e.message}');
    }
  } finally {
    temp.deleteSync(recursive: true);
  }
}
