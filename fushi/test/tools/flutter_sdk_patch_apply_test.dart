// tests-for-changes: ci/apply-flutter-sdk-patches.sh
// tests-for-changes: ci/patches/flutter-sdk/**
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// `ci/apply-flutter-sdk-patches.sh` 自己访问 SDK 的方式（BUG-5789 复审）：
///  1. 调用方带着 git 的仓库局部变量（钩子 / 合并驱动 / `rebase --exec` / `!`
///     别名里跑 bootstrap：绝对路径的 `GIT_DIR` / `GIT_WORK_TREE` /
///     `GIT_INDEX_FILE`）时，`git -C "$sdk_root"` 不覆盖它们；脚本必须先按
///     `git rev-parse --local-env-vars` 清掉，SDK 照常打上补丁，调用方仓库的
///     工作区与索引一个字节都不动（不清变量时 `checkout -- <还原清单>` 落在
///     调用方仓库上）；
///  2. 补丁集为空（删掉最后一个补丁、升级 Flutter 时版本目录被清空或整个删掉）
///     时，git SDK 照样收敛到「HEAD + 空补丁集」= HEAD，写 stamp，重跑不再改动。
///  3. 打过补丁的批处理文件一律 CR LF：已经变成 LF 的（戳记还在）重跑会被认出、
///     写回 CR LF（LF 批处理让 cmd 找不到标签，flutter.bat 死循环）。
///
/// 在临时目录里搭假 SDK（补丁点名的文件取自真 SDK HEAD 的 blob），用脚本副本 +
/// 补丁副本跑，不碰本机共用 SDK。
void main() {
  final String? realSdk = Platform.environment['FLUTTER_ROOT'];
  final String repoRoot = Directory('..').absolute.path.replaceAll('\\', '/');

  late String root;
  late String sdk;
  late String other;
  late String version;
  late List<File> patches;
  late Set<String> touched;

  // 子进程环境：父进程里的 git 仓库变量一个都不带（测试自己控制它们）。
  final Map<String, String> baseEnv = <String, String>{
    for (final MapEntry<String, String> e in Platform.environment.entries)
      if (!e.key.toUpperCase().startsWith('GIT_')) e.key: e.value,
  };
  ProcessResult run(
    String exe,
    List<String> args, {
    String? cwd,
    Map<String, String> extra = const <String, String>{},
  }) => Process.runSync(
    exe,
    args,
    workingDirectory: cwd,
    environment: <String, String>{...baseEnv, ...extra},
    includeParentEnvironment: false,
  );
  void ok(ProcessResult r, String what) {
    expect(r.exitCode, 0, reason: '$what: ${r.stdout}${r.stderr}');
  }

  ProcessResult git(String cwd, List<String> args) => run('git', <String>[
    '-c',
    'user.name=t',
    '-c',
    'user.email=t@t',
    '-c',
    'commit.gpgsign=false',
    '-c',
    'core.autocrlf=false',
    ...args,
  ], cwd: cwd);

  /// 跑脚本副本（`$root/ci/`，补丁目录是它旁边的 `patches/flutter-sdk`）。
  ProcessResult apply([Map<String, String> extra = const <String, String>{}]) =>
      run(
        'sh',
        <String>[
          '-c',
          r'bash "$@"',
          'sh',
          '$root/ci/apply-flutter-sdk-patches.sh',
        ],
        extra: <String, String>{...extra, 'FLUTTER_ROOT': sdk},
      );

  String patchDir() => '$root/ci/patches/flutter-sdk/$version';
  void copyPatches() {
    Directory(patchDir()).createSync(recursive: true);
    for (final File p in patches) {
      p.copySync('${patchDir()}/${p.uri.pathSegments.last}');
    }
  }

  /// SDK 在 packages/ 与 bin/ 下相对 HEAD 改过的文件。
  List<String> sdkChanged() {
    final ProcessResult r = git(sdk, <String>[
      'status',
      '--porcelain',
      '--untracked-files=no',
      '--',
      'packages',
      'bin',
    ]);
    ok(r, 'git status sdk');
    return const LineSplitter().convert(r.stdout as String);
  }

  setUp(() {
    expect(realSdk, isNotNull, reason: 'flutter test 环境必须带 FLUTTER_ROOT');
    final Directory tmp = Directory.systemTemp.createTempSync(
      'sdk_patch_apply_',
    );
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上偶有句柄晚释放；临时目录交给系统清理。
      }
    });
    root = tmp.resolveSymbolicLinksSync().replaceAll('\\', '/');
    sdk = '$root/sdk';
    other = '$root/other';

    patches =
        Directory('$repoRoot/ci/patches/flutter-sdk')
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => f.path.endsWith('.patch'))
            .toList()
          ..sort((File a, File b) => a.path.compareTo(b.path));
    expect(patches, isNotEmpty);
    version = patches.first.parent.uri.pathSegments.lastWhere(
      (String s) => s.isNotEmpty,
    );
    touched = <String>{
      for (final File p in patches)
        for (final RegExpMatch m in RegExp(
          r'^\+\+\+ b/(\S+)',
          multiLine: true,
        ).allMatches(p.readAsStringSync()))
          m.group(1)!,
    };

    // 脚本副本与补丁副本：补丁目录可以随测试删改。
    File('$root/ci/apply-flutter-sdk-patches.sh')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        File(
          '$repoRoot/ci/apply-flutter-sdk-patches.sh',
        ).readAsStringSync().replaceAll('\r\n', '\n'),
      );
    copyPatches();

    // 假 SDK 与「调用方仓库」：两边都跟踪补丁点名的文件（取自真 SDK HEAD），
    // 调用方仓库另有一处未提交改动。
    for (final String repo in <String>[sdk, other]) {
      for (final String rel in <String>{'.gitattributes', ...touched}) {
        final ProcessResult blob = Process.runSync(
          'git',
          <String>['-C', realSdk!, 'show', 'HEAD:$rel'],
          stdoutEncoding: null,
          environment: baseEnv,
          includeParentEnvironment: false,
        );
        expect(blob.exitCode, 0, reason: '真 SDK HEAD 里没有 $rel: ${blob.stderr}');
        String text = utf8
            .decode(blob.stdout as List<int>)
            .replaceAll('\r\n', '\n');
        if (rel.endsWith('.bat')) text = text.replaceAll('\n', '\r\n');
        File('$repo/$rel')
          ..createSync(recursive: true)
          ..writeAsStringSync(text);
      }
      File('$repo/packages/dirty.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('committed\n');
      ok(git(repo, <String>['init', '-q', '-b', 'main']), 'git init $repo');
      ok(git(repo, <String>['add', '-A']), 'git add $repo');
      ok(git(repo, <String>['commit', '-q', '-m', 'init']), 'git commit $repo');
    }
    File('$other/packages/dirty.txt').writeAsStringSync('caller work\n');

    File('$sdk/bin/cache/flutter.version.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"frameworkVersion": "$version"}\n');
  });

  test('调用方带 GIT_DIR / GIT_WORK_TREE / GIT_INDEX_FILE：只动 SDK，调用方仓库不变', () {
    // SDK 里也有一处补丁没点名的改动：脚本要把它还原到 SDK 的 HEAD。
    File('$sdk/packages/dirty.txt').writeAsStringSync('stray edit\n');
    final ProcessResult otherStatusBefore = git(other, <String>[
      'status',
      '--porcelain',
    ]);

    final ProcessResult r = apply(<String, String>{
      'GIT_DIR': '$other/.git',
      'GIT_WORK_TREE': other,
      'GIT_INDEX_FILE': '$other/.git/index',
    });
    ok(r, 'ci/apply-flutter-sdk-patches.sh（带调用方的 git 变量）');

    for (final String rel in touched.where((String r) => r.endsWith('.bat'))) {
      expect(
        File('$sdk/$rel').readAsStringSync(),
        contains('git rev-parse --local-env-vars'),
        reason: 'SDK 的 $rel 没打上补丁：${r.stdout}',
      );
    }
    expect(
      // 还原出来的行尾随 SDK 的 .gitattributes（Windows 上可能是 CR LF）。
      File('$sdk/packages/dirty.txt').readAsStringSync().replaceAll('\r', ''),
      'committed\n',
      reason: 'SDK 里补丁没点名的改动应还原到 SDK 的 HEAD',
    );
    expect(
      File('$other/packages/dirty.txt').readAsStringSync(),
      'caller work\n',
      reason: '调用方仓库的未提交改动被还原了',
    );
    // porcelain 两栏同时反映索引（暂存栏）与工作区：索引被动过也会变。
    expect(
      git(other, <String>['status', '--porcelain']).stdout,
      otherStatusBefore.stdout,
      reason: '调用方仓库的索引或工作区被改动了',
    );
  });

  test('打过补丁的 .bat 被写成 LF（戳记仍在）：重跑恢复 CR LF，再跑才 up to date', () {
    // 2026-12-03 dist worker 现场：shared.bat / flutter.bat 变成 LF 后，cmd 找不到
    // `:do_ensure_engine_version`，`|| GOTO acquire_lock` 无限重试，flutter --version
    // 永不返回。旧脚本以被替换的文件自己为行尾参照、戳记的 diff 又剥掉了 CR，
    // 所以 LF 永远修不回来。
    final List<String> bats = touched
        .where((String r) => r.endsWith('.bat'))
        .toList();
    expect(bats, isNotEmpty, reason: '补丁集里应有 SDK 启动脚本');
    bool allCrlf(String rel) {
      final String t = File('$sdk/$rel').readAsStringSync();
      return '\n'.allMatches(t).length == '\r\n'.allMatches(t).length;
    }

    ok(apply(), '打上全部补丁');
    for (final String rel in bats) {
      expect(allCrlf(rel), isTrue, reason: '$rel 打补丁后应是 CR LF');
    }

    for (final String rel in bats) {
      final File f = File('$sdk/$rel');
      f.writeAsStringSync(f.readAsStringSync().replaceAll('\r\n', '\n'));
    }
    final ProcessResult healed = apply();
    ok(healed, 'LF 启动脚本上重跑');
    expect(
      healed.stdout as String,
      isNot(contains('Flutter SDK patches up to date')),
      reason: 'LF 的启动脚本不能被当成已是目标状态',
    );
    for (final String rel in bats) {
      expect(allCrlf(rel), isTrue, reason: '$rel 应恢复成 CR LF：${healed.stdout}');
      expect(
        File('$sdk/$rel').readAsStringSync(),
        contains('git rev-parse --local-env-vars'),
        reason: '$rel 恢复后仍应带着补丁',
      );
    }
    final ProcessResult again = apply();
    ok(again, '恢复后重跑');
    expect(again.stdout as String, contains('Flutter SDK patches up to date'));
  });

  test('补丁集为空（版本目录清空 / 删掉）：git SDK 回到 HEAD，写 stamp，重跑不改', () {
    ok(apply(), '打上全部补丁');
    expect(sdkChanged(), isNotEmpty, reason: '补丁没打上');

    // 删掉最后一个补丁：版本目录还在、里面没有补丁。
    for (final FileSystemEntity f in Directory(patchDir()).listSync()) {
      f.deleteSync();
    }
    final ProcessResult emptied = apply();
    ok(emptied, '空版本目录');
    expect(sdkChanged(), isEmpty, reason: 'SDK 没回到 HEAD：${emptied.stdout}');
    final ProcessResult again = apply();
    ok(again, '空版本目录（重跑）');
    expect(again.stdout as String, contains('Flutter SDK patches up to date'));

    // 重新打上，再把版本目录整个删掉（升级 Flutter 时清掉旧版本目录）。
    copyPatches();
    ok(apply(), '重新打上全部补丁');
    expect(sdkChanged(), isNotEmpty);
    Directory(patchDir()).deleteSync(recursive: true);
    final ProcessResult removed = apply();
    ok(removed, '没有版本目录');
    expect(sdkChanged(), isEmpty, reason: 'SDK 没回到 HEAD：${removed.stdout}');
  });
}
