// tests-for-changes: fushi/tool/dist_test/**

import 'dart:io';

import 'package:test/test.dart';

/// dist_test worker 脚本（`tool/dist_test/*.sh`）的测试夹具：把要跑的脚本连同它
/// **递归引入**的同伴一起装进假 checkout。纯文件工具，与设计系统无关。
///
/// 为什么要单一实现：worker 脚本拆出共用部分（如 `worker_proc.sh`）后，各测试
/// 手抄一份「要复制哪些文件」的清单，脚本一改引入关系夹具就少装同伴，脚本在
/// 假 checkout 里跑到一半才报找不到（dist_shim_test 曾因此变红）。夹具跟着脚本
/// 的真实引入关系走；测试只列它自己直接执行 / source 的脚本。
///
/// 「引入」有两种，都要跟：
/// - **source**：`. x.sh` / `source x.sh`，少装直接报错；
/// - **直接执行**：`bash x.sh`（含前面带 `exec` / `env …` 的写法），如
///   `worker_slot.sh` 执行 `worker_kill.sh`、`worker_shim.sh` 执行
///   `worker_kill / prepare / run / analyze / build`、`worker_prepare.sh` 执行
///   `worker_watch / cache`。这些执行点大多带 `[ -f … ]` 保护，少装一个**不报错、
///   悄悄跳过那段逻辑**——比 source 少装更难发现，所以同样按真实关系补齐。
///
/// 不跟的（如实）：`"$W/slot.sh"` 这类装到 checkout 之外的部署副本（由
/// `worker_setup.sh` 安装，测试自己按部署位置放）。

/// worker 脚本的目录（相对 `fushi/`，测试的工作目录）。
const String distWorkerScriptsDir = 'tool/dist_test';

/// 同目录脚本的三种路径写法：`tool/dist_test/x.sh`（cd 到 fushi/ 后）、
/// `fushi/tool/dist_test/x.sh`（cd 到仓库根后）、`"$here/x.sh"`。
const String _siblingPath =
    r'"?(?:\$here/|(?:fushi/)?tool/dist_test/)([\w.-]+\.sh)\b';

/// 一处引入同目录脚本：行首 `.` / `source`，或任意位置的 `bash`（直接执行）。
final RegExp _siblingReference = RegExp(
  r'(?:^[ \t]*(?:\.|source)|\bbash)[ \t]+' + _siblingPath,
  multiLine: true,
);

/// 任意一处引入（不论写法）：行首 source，或 `bash` 执行 dist_test 目录 /
/// `$here` 下的东西。自检要求它与 [_siblingReference] 处数相等。
final RegExp _anyReference = RegExp(
  r'^[ \t]*(?:\.|source)[ \t]+\S'
  r'|\bbash[ \t]+"?(?:\S*dist_test/|\$here/)',
  multiLine: true,
);

/// 把 worker 脚本 [name] 连同它（递归）source / 直接执行的同目录脚本一起装进假
/// checkout [checkout] 的 `fushi/tool/dist_test/`，返回该目录路径（正斜杠）。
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
    pending.addAll(workerScriptCompanions(source.readAsStringSync()));
  }
  return destPath;
}

/// 脚本正文 [script] 里 source / 直接执行的同目录脚本名（按出现顺序，可重复）。
List<String> workerScriptCompanions(String script) => <String>[
  for (final RegExpMatch m in _siblingReference.allMatches(script)) m.group(1)!,
];

/// [installWorkerScript] 的自检：每个 worker 脚本里的每一处引入（source 与直接
/// 执行）都要被它认得——认不全，夹具就会少装同伴。
void expectWorkerScriptSourcesRecognised() {
  int scripts = 0;
  for (final FileSystemEntity e in Directory(distWorkerScriptsDir).listSync()) {
    if (e is! File || !e.path.endsWith('.sh')) continue;
    scripts++;
    final String text = e.readAsStringSync();
    expect(
      _siblingReference.allMatches(text).length,
      _anyReference.allMatches(text).length,
      reason: '${e.path} 里有夹具认不得的引入 / 执行写法',
    );
  }
  expect(scripts, greaterThan(0), reason: '$distWorkerScriptsDir 下没有脚本');
}
