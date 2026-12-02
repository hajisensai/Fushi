import 'dart:io';

import 'package:test/test.dart';

/// dist_test worker 脚本（`tool/dist_test/worker_*.sh`）的测试夹具：把要跑的脚本
/// 连同它**递归 source** 的同伴一起装进假 checkout。纯文件工具，与设计系统无关。
///
/// 为什么要单一实现：worker 脚本拆出共用部分（如 `worker_proc.sh`）后，各测试
/// 手抄一份「要复制哪些文件」的清单，脚本一改引入关系夹具就少装同伴，脚本在
/// 假 checkout 里跑到一半才报找不到（dist_shim_test 曾因此变红）。夹具跟着脚本
/// 的真实引入关系走；测试只列它自己直接执行 / source 的脚本。

/// worker 脚本的目录（相对 `fushi/`，测试的工作目录）。
const String distWorkerScriptsDir = 'tool/dist_test';

/// 一行 `. <路径>/xxx.sh`（或 `source`）引入的同目录脚本名。worker 脚本按三种写法
/// 引入同伴：`tool/dist_test/x.sh`（cd 到 fushi/ 后）、`fushi/tool/dist_test/x.sh`
/// （cd 到仓库根后）、`"$here/x.sh"`。
final RegExp _sourcedSibling = RegExp(
  r'''^\s*(?:\.|source)\s+"?(?:\$here/|(?:fushi/)?tool/dist_test/)([\w.-]+\.sh)"?\s*$''',
  multiLine: true,
);

/// 任意一行 source 引入（不论写法）。
final RegExp _anySource = RegExp(r'^\s*(?:\.|source)\s+\S', multiLine: true);

/// 把 worker 脚本 [name] 连同它（递归）source 的同目录脚本一起装进假 checkout
/// [checkout] 的 `fushi/tool/dist_test/`，返回该目录路径（正斜杠）。
String installWorkerScript(String name, Directory checkout) {
  final String destPath =
      '${checkout.path.replaceAll(r'\', '/')}'
      '/fushi/$distWorkerScriptsDir';
  Directory(destPath).createSync(recursive: true);
  final Set<String> done = <String>{};
  final List<String> pending = <String>[name];
  while (pending.isNotEmpty) {
    final String script = pending.removeLast();
    if (!done.add(script)) continue;
    final File source = File('$distWorkerScriptsDir/$script');
    source.copySync('$destPath/$script');
    for (final RegExpMatch m in _sourcedSibling.allMatches(
      source.readAsStringSync(),
    )) {
      pending.add(m.group(1)!);
    }
  }
  return destPath;
}

/// [installWorkerScript] 的自检：每个 worker 脚本里的每一处 source 引入都要被
/// 它认得——认不全，夹具就会少装同伴。
void expectWorkerScriptSourcesRecognised() {
  int scripts = 0;
  for (final FileSystemEntity e in Directory(distWorkerScriptsDir).listSync()) {
    if (e is! File || !e.path.endsWith('.sh')) continue;
    scripts++;
    final String text = e.readAsStringSync();
    expect(
      _sourcedSibling.allMatches(text).length,
      _anySource.allMatches(text).length,
      reason: '${e.path} 里有夹具认不得的引入写法',
    );
  }
  expect(scripts, greaterThan(0), reason: '$distWorkerScriptsDir 下没有脚本');
}
