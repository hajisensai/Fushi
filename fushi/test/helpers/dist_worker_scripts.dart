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
/// 写法：`"$WD/x.sh"` / `"$here/x.sh"`（脚本自己所在目录）、`"$SCRIPTS/x.sh"`
/// （slot.sh 找装好的脚本）、`"$W/x.sh"` 与 `installed_script x.sh`（shim 跑装在
/// ~/.fushi-worker 的副本），以及老写法 `(fushi/)tool/dist_test/x.sh`。
///
/// 装到 checkout 之外的部署副本（worker_files.txt 列的全套，`worker_setup.sh`
/// 装进 ~/.fushi-worker）用 [installWorkerFiles] 按清单装。

/// worker 脚本的目录（相对 `fushi/`，测试的工作目录）。
const String distWorkerScriptsDir = 'tool/dist_test';

/// 同目录脚本的三种路径写法：`tool/dist_test/x.sh`（cd 到 fushi/ 后）、
/// `fushi/tool/dist_test/x.sh`（cd 到仓库根后）、`"$here/x.sh"`。
const String _siblingPath =
    r'"?(?:\$(?:here|WD|SCRIPTS)/|\$W/(?=worker_)|(?:fushi/)?tool/dist_test/)'
    r'([\w.-]+\.sh)\b';

/// 一处引入同目录脚本：行首 `.` / `source`，任意位置的 `bash`（直接执行），或
/// shim 的 `installed_script x.sh`。
final RegExp _siblingReference = RegExp(
  r'(?:^[ \t]*(?:\.|source)|\bbash)[ \t]+' +
      _siblingPath +
      r'|\binstalled_script[ \t]+([\w.-]+\.sh)\b',
  multiLine: true,
);

/// 任意一处引入（不论写法）：行首 source，或 `bash` 执行 dist_test 目录 /
/// 脚本目录变量下的东西，或 `installed_script`。自检要求它与
/// [_siblingReference] 处数相等。
///
/// 不算：source 被跑的快照（checkout 参数 `$1`）里 dist_test 以外的文件，如
/// `worker_proc.sh` 的 `. "$1/tool/flutter_sdk_env.sh"`——那是快照自带的、
/// 有 `[ -f ]` 保护，不是要随脚本装的同伴（5efd9cb089 起；夹具自检因它在
/// develop 上一直红，BUG-5916 跑 local_gate 时查出）。
final RegExp _anyReference = RegExp(
  r'^[ \t]*(?:\.|source)[ \t]+(?!"?\$1/tool/(?!dist_test/))\S'
  r'|\bbash[ \t]+"?(?:\S*dist_test/|\$(?:here|WD|SCRIPTS)/|\$W/worker_)'
  r'|\binstalled_script[ \t]+\S',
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
  for (final RegExpMatch m in _siblingReference.allMatches(script))
    m.group(1) ?? m.group(2)!,
];

/// Installs every file worker_files.txt lists into [home] under its
/// installed name, as worker_setup.sh does (the shim, slot.sh, the job
/// scripts, the list as files.txt); returns [home]'s path (forward slashes).
/// [except] names installed files left out (a test of a node without
/// slot.sh, say).
String installWorkerFiles(
  Directory home, {
  Set<String> except = const <String>{},
}) {
  final String to = home.path.replaceAll(r'\', '/');
  for (final String line in File(
    '$distWorkerScriptsDir/worker_files.txt',
  ).readAsLinesSync()) {
    final List<String> w = line
        .trim()
        .split(RegExp(r'\s+'))
        .where((String x) => x.isNotEmpty)
        .toList();
    if (w.isEmpty || w.first.startsWith('#') || except.contains(w[1])) {
      continue;
    }
    File('$distWorkerScriptsDir/${w[0]}').copySync('$to/${w[1]}');
  }
  return to;
}

/// The environment a worker script under test runs with: [extra] (over this
/// process's, which the caller still inherits), every worker control
/// (`DIST_*`) this process inherited blanked unless [extra] gives it a value of
/// its own -- a copy of this process's environment in [extra] does not count.
/// Blank reads as unset in the scripts (`${DIST_X:-default}`,
/// `[ -z "${DIST_X:-}" ]`).
///
/// Why: on a real dist worker these suites run inside a batch whose
/// worker_run.sh exported DIST_CHECKOUT / DIST_TENURE / DIST_MEM_* (develop's
/// copy before 2026-12-07 did not keep them out of the work). A script under
/// test then went to work on that real checkout instead of its fake one:
/// worker_run.sh removed the batch's own TMPDIR, worker_kill.sh ended the
/// batch's holder, and the batch died with exit 143 (PR #5003 on self-mac).
Map<String, String> workerScriptEnv([
  Map<String, String> extra = const <String, String>{},
]) {
  final Map<String, String> inherited = Platform.environment;
  return <String, String>{
    ...extra,
    for (final MapEntry<String, String> e in inherited.entries)
      if (e.key.startsWith('DIST_') &&
          (extra[e.key] == null || extra[e.key] == e.value))
        e.key: '',
  };
}

/// Whether process [pid] (as [bash] sees it) still runs.
///
/// `kill -0` alone does not say so: it also succeeds on a process that has
/// ended but that its parent has not reaped yet. What a worker script kills
/// is an orphan by then, reaped by PID 1 -- at once under a normal init, only
/// seconds later or never under a container's. Git Bash's `ps` has no `-o`;
/// it prints nothing here and `kill -0` decides, as it should: there are no
/// unreaped processes to see there.
bool workerProcessRuns(String bash, String pid) =>
    Process.runSync(bash, <String>[
      '-c',
      r'kill -0 "$1" 2> /dev/null || exit 1; '
          r'case "$(ps -o stat= -p "$1" 2> /dev/null)" in Z*) exit 1 ;; esac',
      'workerProcessRuns',
      pid,
    ], environment: workerScriptEnv()).exitCode ==
    0;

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
