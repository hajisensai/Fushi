// 守卫：packages/ 下每个包要么参加根 pub workspace 的统一求解，要么登记在
// tool/pub_get_standalone.sh 里各自求解——没有第三种状态；各自求解的包在每个
// 「装依赖」的入口都真的被解析。
//
// 背景：packages/fushi_lints（analyzer 插件）要的 analyzer 大版本由分析服务器定，
// 应用侧代码生成器（drift_dev 一族）要的由它们各自定，放进同一次求解会互相卡死
// （2026-11-28：fushi_lints 要 analyzer 14，fushi_core 钉的 drift_dev 2.34.5 要
// analyzer 13，整个 workspace 无解）。所以它退出 workspace，有自己入库的 lock。
// 退出之后最容易坏的是「某个入口忘了解析它」：门 / 包测试在那条路上找不到依赖。
//
// 纯 dart:io，不依赖 Flutter 运行时。

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/workspace_pubspec.dart';

const String _script = 'tool/pub_get_standalone.sh';

/// 会「装依赖」的入口：每个都必须调 [_script]（清单只在脚本里写一次）。
const Map<String, String> _resolvers = <String, String>{
  'tool/bootstrap.ps1': 'Windows 本机 bootstrap（tool/setup_worktree.ps1 调它）',
  'tool/bootstrap.sh': 'Linux / macOS 本机 bootstrap',
  'pubspec.yaml': 'melos bootstrap 的 post 钩子',
  'fushi/tool/dist_test/worker_prepare.sh': 'dist worker 的 prepare',
  'packages/fushi_lints/tool/ci_gate.sh': 'CI 上 fushi_lints 门的入口',
  // 格式化器按「文件属于哪个包」取语言版本：各自求解的包没解析时，它只找得到根
  // package_config，把文件算给根包 fushi_workspace、按根包的语言版本排版，和本机
  // （bootstrap 解析过）排出来的不是同一种风格。
  '.github/workflows/dart-format.yml':
      'CI 的 dart format 门（tool/dart_format.sh）',
};

/// 一行是不是在**调** [_script]：命令位置（行首、workflow 步骤的 `run:` 之后，或
/// `&&` 之后）上的 `bash` / PowerShell 的 `& $gitBash`，紧跟脚本路径。报错文字、
/// 注释、echo 里提到这个文件名的不算（tool/bootstrap.ps1 的 throw 文字里就有它）。
final RegExp _call = RegExp(
  r'(?:^(?:run:)?|&&)\s*(?:bash|&\s*\$gitBash)\s+"?[^\s"]*tool/pub_get_standalone\.sh'
  r'(?=["\s]|$)',
);

bool _callsScript(String line) => _call.hasMatch(line.trim());

/// [_script] 里 `standalone_packages=( … )` 列出的仓库相对路径。
List<String> _standalone(String script) {
  final RegExpMatch? block = RegExp(
    r'^standalone_packages=\(\n((?:.*\n)*?)\)$',
    multiLine: true,
  ).firstMatch(script);
  if (block == null) fail('$_script 里找不到 standalone_packages=( … ) 清单');
  return <String>[
    for (final String line in block[1]!.split('\n'))
      if (line.trim().isNotEmpty && !line.trim().startsWith('#')) line.trim(),
  ];
}

void main() {
  // 测试的 cwd 是 fushi/，仓库根在上一级。
  String read(String repoPath) =>
      File('../$repoPath').readAsStringSync().replaceAll('\r\n', '\n');

  // 路径照测试的 cwd 写全（../tool/…）：ci-config-gate.yml 按这个字样挑「守着根 tool/
  // 脚本」的测试，改那个脚本的 PR 才会跑到本文件。
  final List<String> standalone = _standalone(
    File(
      '../tool/pub_get_standalone.sh',
    ).readAsStringSync().replaceAll('\r\n', '\n'),
  );
  final WorkspacePubspec workspace = WorkspacePubspec.load();

  test('packages/ 下每个包：workspace 成员，或登记为各自求解，二者恰居其一', () {
    final List<String> packages = <String>[
      for (final FileSystemEntity e in Directory('../packages').listSync())
        if (e is Directory && File('${e.path}/pubspec.yaml').existsSync())
          'packages/${e.uri.pathSegments.lastWhere((String s) => s.isNotEmpty)}',
    ]..sort();
    expect(packages.length, greaterThanOrEqualTo(20), reason: '枚举塌了：实测 24 个包');
    expect(standalone, isNotEmpty);
    expect(packages, containsAll(standalone), reason: '登记了不存在的包');

    for (final String package in packages) {
      final String pubspec = read('$package/pubspec.yaml');
      final bool member = workspace.members.contains(package);
      final bool resolvesInWorkspace = RegExp(
        r'^resolution:\s*workspace\s*$',
        multiLine: true,
      ).hasMatch(pubspec);
      if (standalone.contains(package)) {
        expect(member, isFalse, reason: '$package 登记为各自求解，却还列在根 workspace 里');
        expect(
          resolvesInWorkspace,
          isFalse,
          reason: '$package 登记为各自求解，pubspec 却写着 resolution: workspace',
        );
      } else {
        expect(
          member && resolvesInWorkspace,
          isTrue,
          reason:
              '$package 既不是完整的 workspace 成员（根 pubspec 的 workspace: 列表 + '
              '自己的 resolution: workspace），也没登记在 $_script：它的依赖没人解析',
        );
      }
    }
  });

  test('各自求解的包的 pubspec.lock 入库', () {
    for (final String package in standalone) {
      final ProcessResult tracked = Process.runSync('git', <String>[
        'ls-files',
        '--error-unmatch',
        '$package/pubspec.lock',
      ], workingDirectory: '..');
      expect(
        tracked.exitCode,
        0,
        reason:
            '$package/pubspec.lock 没被 git 追踪（.gitignore 的 packages/*/pubspec.lock '
            '要给它开例外）：不入库的话 CI 每次全新解析，门与包测试跑的版本没人钉',
      );
    }
  });

  test('调用形状：命令位置上的 bash / Git Bash，提到文件名的文字不算', () {
    for (final String line in <String>[
      'bash tool/pub_get_standalone.sh',
      '  bash tool/pub_get_standalone.sh --enforce-lockfile',
      r'bash "$here/../../../tool/pub_get_standalone.sh" --enforce-lockfile',
      r'    & $gitBash tool/pub_get_standalone.sh',
      '        run: bash tool/pub_get_standalone.sh --enforce-lockfile',
      r'"$py" tool/x.py fetch && bash tool/pub_get_standalone.sh && bash ci/y.sh',
    ]) {
      expect(_callsScript(line), isTrue, reason: line);
    }
    for (final String line in <String>[
      r'    throw "tool/pub_get_standalone.sh failed (bash: $gitBash, exit 1)."',
      '# bash tool/pub_get_standalone.sh',
      '      # run: bash tool/pub_get_standalone.sh',
      '      # （tool/pub_get_standalone.sh）同样在这里各自解析。',
      'echo "run: bash tool/pub_get_standalone.sh"',
      'bash tool/other.sh # 不是 tool/pub_get_standalone.sh',
      'bash tool/pub_get_standalone.sh.bak',
    ]) {
      expect(_callsScript(line), isFalse, reason: line);
    }
  });

  test('每个装依赖的入口都调 $_script', () {
    for (final MapEntry<String, String> e in _resolvers.entries) {
      expect(
        read(e.key).split('\n').any(_callsScript),
        isTrue,
        reason: '${e.key}（${e.value}）没有调 $_script：这条路上各自求解的包没被解析',
      );
    }
  });
}
