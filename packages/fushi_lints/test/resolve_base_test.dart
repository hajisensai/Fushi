import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// `tool/resolve_base.sh` 的行为：定基线、缺的提交向 origin 取，**并且不改变仓库
/// 的浅 / 深状态**。
///
/// 起因（2026-11-28）：它的前身在基线为空 / 本地缺基线时无条件带浅取参数
/// 取，在完整克隆里那会写 .git 下的浅边界文件、把历史截断在基线提交——开发者本机
/// 主 checkout 与全部 worktree 共用的仓库真的被截断过一次。所以每条用例都在
/// 真 git 仓库上跑脚本，然后直接量「还是不是浅克隆、历史还剩多少提交」。
void main() {
  // 包测试从 packages/fushi_lints 跑。
  final String script = p
      .join(Directory.current.path, 'tool', 'resolve_base.sh')
      .replaceAll(r'\', '/');
  final String bash = _bashExecutable();

  late Directory sandbox;
  late Directory origin;
  late List<String> commits;

  /// 在 [dir] 里跑 git [args]，失败即测试失败。参数表直接写在起进程的调用里
  /// （全仓 git 登记面守卫 fushi/test/tools/git_entry_env_test.dart 只认这种
  /// 写法），不经「第一个词是可执行文件」的通用命令表转手。
  String runGit(Directory dir, List<String> args) {
    final ProcessResult r = Process.runSync(
      'git',
      args,
      workingDirectory: dir.path,
    );
    if (r.exitCode != 0) {
      fail('git ${args.join(' ')} -> ${r.exitCode}\n${r.stdout}\n${r.stderr}');
    }
    return (r.stdout as String).trim();
  }

  String git(Directory dir, List<String> args) => runGit(dir, <String>[
    '-c',
    'user.name=t',
    '-c',
    'user.email=t@example.invalid',
    '-c',
    'commit.gpgsign=false',
    '-c',
    'protocol.file.allow=always',
    ...args,
  ]);

  String commit(Directory dir, String name) {
    File(p.join(dir.path, 'f.txt')).writeAsStringSync('$name\n');
    git(dir, <String>['add', 'f.txt']);
    git(dir, <String>['commit', '-q', '-m', name]);
    return git(dir, <String>['rev-parse', 'HEAD']);
  }

  /// origin 的 file:// 地址（只有走传输协议的克隆才会真的变浅）。
  String originUrl() => Uri.directory(origin.path).toString();

  Directory clone(String name, {int? depth}) {
    final Directory dir = Directory(p.join(sandbox.path, name));
    // 下面带浅取参数的那一行在全仓的浅取守卫（fushi/test/tools/
    // shallow_fetch_guard.dart）里逐行登记过：是 clone 进沙箱里的新目录，
    // 不是在已有仓库里取。改那一行要同步改登记。
    runGit(sandbox, <String>[
      '-c',
      'protocol.file.allow=always',
      'clone',
      '-q',
      if (depth != null) '--depth=$depth',
      '--branch',
      'feature',
      originUrl(),
      dir.path,
    ]);
    return dir;
  }

  ProcessResult resolve(Directory repo, String requested) => Process.runSync(
    bash,
    <String>[script, requested],
    workingDirectory: repo.path,
    // 脚本的说明是 UTF-8；Windows 上默认按系统代码页解会成乱码。
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );

  bool isShallow(Directory repo) =>
      git(repo, <String>['rev-parse', '--is-shallow-repository']) == 'true';

  int historyLength(Directory repo) =>
      int.parse(git(repo, <String>['rev-list', '--count', 'HEAD']));

  bool hasCommit(Directory repo, String sha) =>
      Process.runSync('git', <String>[
        'cat-file',
        '-e',
        '$sha^{commit}',
      ], workingDirectory: repo.path).exitCode ==
      0;

  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('fushi_lints_base_');
    origin = Directory(p.join(sandbox.path, 'origin'))..createSync();
    git(origin, <String>['init', '-q', '-b', 'develop']);
    // 与 GitHub 一致：允许按 SHA 取可达的提交。
    git(origin, <String>['config', 'uploadpack.allowReachableSHA1InWant', '1']);
    commits = <String>[
      for (int i = 0; i < 4; i++) commit(origin, 'develop $i'),
    ];
    // feature 从 develop 的第 2 个提交分出去，自己再走 3 个提交：develop 的尖端
    // 不在 feature 的历史里。
    git(origin, <String>['checkout', '-q', '-b', 'feature', commits[1]]);
    for (int i = 0; i < 3; i++) {
      commit(origin, 'feature $i');
    }
    git(origin, <String>['checkout', '-q', 'develop']);
  });

  tearDown(() {
    try {
      sandbox.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上 git 的只读对象文件偶尔删不掉；临时目录由系统清。
    }
  });

  group('完整克隆跑完仍然是完整克隆', () {
    test('没给基线 -> origin 上 develop 的尖端（本地已有，不取）', () {
      final Directory repo = clone('full');
      final int before = historyLength(repo);

      final ProcessResult r = resolve(repo, '');

      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect((r.stdout as String).trim(), commits.last);
      expect(isShallow(repo), isFalse);
      expect(historyLength(repo), before);
    });

    test('全零的 before（新分支首次 push）同样取 develop 的尖端', () {
      final Directory repo = clone('full');

      final ProcessResult r = resolve(repo, '0' * 40);

      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect((r.stdout as String).trim(), commits.last);
      expect(isShallow(repo), isFalse);
    });

    test('基线提交本地没有 -> 不带 depth 地取来，历史不截断', () {
      final Directory repo = clone('full');
      final int before = historyLength(repo);
      final String newer = commit(origin, 'develop 4');
      expect(hasCommit(repo, newer), isFalse);

      final ProcessResult r = resolve(repo, newer);

      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect((r.stdout as String).trim(), newer);
      expect(hasCommit(repo, newer), isTrue);
      expect(isShallow(repo), isFalse);
      expect(historyLength(repo), before);
      // 取来的基线也带着完整历史，不是孤零零一个提交。
      expect(git(repo, <String>['rev-list', '--count', newer]), '5');
    });

    test('没给基线、develop 尖端本地没有 -> 取来，仍然不浅', () {
      final Directory repo = clone('full');
      final int before = historyLength(repo);
      final String newer = commit(origin, 'develop 4');

      final ProcessResult r = resolve(repo, '');

      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect((r.stdout as String).trim(), newer);
      expect(isShallow(repo), isFalse);
      expect(historyLength(repo), before);
    });
  });

  group('浅克隆（CI）里只按需取基线那一个提交', () {
    test('基线提交本地没有 -> 取到，仓库仍是浅克隆、HEAD 的历史不变', () {
      final Directory repo = clone('shallow', depth: 1);
      expect(isShallow(repo), isTrue);
      expect(historyLength(repo), 1);
      expect(hasCommit(repo, commits[1]), isFalse);

      final ProcessResult r = resolve(repo, commits[1]);

      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect((r.stdout as String).trim(), commits[1]);
      expect(hasCommit(repo, commits[1]), isTrue);
      expect(isShallow(repo), isTrue);
      expect(historyLength(repo), 1);
      // 只取了那一个提交，没有把它的祖先也拖下来。
      expect(hasCommit(repo, commits[0]), isFalse);
    });

    test('没给基线 -> develop 的尖端', () {
      final Directory repo = clone('shallow', depth: 1);

      final ProcessResult r = resolve(repo, '');

      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect((r.stdout as String).trim(), commits.last);
      expect(hasCommit(repo, commits.last), isTrue);
      expect(isShallow(repo), isTrue);
      expect(historyLength(repo), 1);
    });
  });

  group('取不到基线就报错退出，不改仓库', () {
    test('origin 上不存在的 SHA', () {
      final Directory repo = clone('full');
      final int before = historyLength(repo);

      final ProcessResult r = resolve(repo, 'deadbeef' * 5);

      expect(r.exitCode, isNot(0));
      expect(r.stdout, isEmpty);
      expect(r.stderr, contains('取基线提交'));
      expect(isShallow(repo), isFalse);
      expect(historyLength(repo), before);
    });

    test('既不是本地提交也不是完整 SHA（分支名、短 SHA）', () {
      final Directory repo = clone('full');

      final ProcessResult r = resolve(repo, 'no-such-branch');

      expect(r.exitCode, isNot(0));
      expect(r.stdout, isEmpty);
      expect(r.stderr, contains('不是完整 SHA'));
      expect(isShallow(repo), isFalse);
    });

    test('问不到 origin（没有这个 remote）', () {
      final Directory repo = clone('full');
      git(repo, <String>['remote', 'remove', 'origin']);

      final ProcessResult r = resolve(repo, '');

      expect(r.exitCode, isNot(0));
      expect(r.stdout, isEmpty);
      expect(r.stderr, contains('定不了基线'));
      expect(isShallow(repo), isFalse);
    });
  });
}

/// Windows 上 `Process.run('bash')` 先命中 System32 的 WSL bash（路径、git 全对
/// 不上），顺着 git 的安装位置找 Git Bash（同 fushi/test/tools 下的脚本测试）。
String _bashExecutable() {
  if (!Platform.isWindows) return 'bash';
  final ProcessResult where = Process.runSync('where', <String>['git']);
  for (final String line in (where.stdout as String).split(RegExp(r'\r?\n'))) {
    final String gitPath = line.trim();
    if (gitPath.isEmpty) continue;
    Directory dir = File(gitPath).parent;
    for (int i = 0; i < 3; i++) {
      final File bash = File(p.join(dir.path, 'bin', 'bash.exe'));
      if (bash.existsSync()) return bash.path;
      dir = dir.parent;
    }
  }
  return 'bash';
}
