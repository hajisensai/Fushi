// tests-for-changes: ci/patches/flutter-sdk/**
// tests-for-changes: ci/apply-flutter-sdk-patches.sh
// tests-for-changes: ci/apply-patches.sh
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// BUG-5789 / BUG-5749：git 在 linked worktree 里给钩子、合并驱动、
/// `rebase --exec`、`!` 别名导出绝对路径的 `GIT_DIR` / `GIT_WORK_TREE`。带着它们
/// 起 Flutter SDK 的启动脚本，`bin/internal/shared.bat:75`（`shared.sh:124`）的
/// `git rev-parse HEAD` 读到的是调用方仓库的 HEAD，与 `flutter_tools.stamp` 不符
/// → 删 `bin/cache/flutter.version.json`、重建工具，重建的 app-jit 训练运行按继承
/// 来的 `GIT_DIR` 把调用方仓库的提交写成 SDK 版本（2026-12-03 03:40 本机共用 SDK
/// 实测被写成 Fushi 提交）。钩子块再怎么清变量，旧 ref 的 setup 都能把块降级，所以
/// 根本解落在 SDK 启动脚本自己：`ci/patches/flutter-sdk/<版本>/0004-*` 让
/// `flutter` / `dart` 管理 SDK 的步骤与 flutter 工具本身都不带调用方的 git 仓库
/// 局部变量（`dart` 起的用户程序照旧拿到调用方的变量）。
///
/// 本测试在临时目录里搭一份假 SDK 实测，**不碰本机共用 SDK**（只读它 HEAD 的
/// blob）：
///  1. 启动脚本与补丁点名的文件取自真 SDK 的 HEAD（`git show`），`.gitattributes`
///     一并带上，`.bat` 按 SDK 的 `eol=crlf` 写成 CR LF；
///  2. 用 `ci/apply-flutter-sdk-patches.sh` 打补丁（与 bootstrap / CI 同一条路径），
///     验 `.bat` 打完仍是 CR LF（LF 行尾的批处理会在标签 / GOTO 上错位）、
///     重跑不改任何文件；
///  3. `bin/cache/dart-sdk/bin/dart[.exe]` 是编译出来的探针：记下每次被谁起、看到的
///     `GIT_DIR`，并按 flutter_tools 的 `FlutterVersion` 行为在没有版本缓存时用
///     `git log` 在 FLUTTER_ROOT 里算版本、写回缓存（`version.dart:85-130`）；
///  4. 先在干净环境里跑一次 `flutter --version` 建好 stamp 与版本缓存，再带另一个
///     仓库的 `GIT_DIR` / `GIT_WORK_TREE` 跑 `flutter --version`：stamp 与版本缓存
///     字节不变、不重建工具、工具进程看不到 `GIT_DIR`；删掉版本缓存再跑，写回的
///     必须是 SDK 自己的 HEAD；`dart` 起的程序仍看得到调用方的 `GIT_DIR`。
///
/// 变异验证：删掉 0004 补丁（或去掉其中任一处清变量）本测试红。
void main() {
  // 两条路径各跑各的平台：Windows 上 bin/flutter 转给 flutter.bat → shared.bat；
  // macOS / Linux 走 bin/flutter → shared.sh。
  test(
    'Windows（flutter.bat / dart.bat → shared.bat）：带 GIT_DIR / GIT_WORK_TREE 不改写 SDK 的 stamp 与版本缓存',
    () => _launcherScenario(windows: true),
    testOn: 'windows',
    timeout: const Timeout(Duration(minutes: 5)),
  );
  test(
    'POSIX（bin/flutter / bin/dart → shared.sh）：带 GIT_DIR / GIT_WORK_TREE 不改写 SDK 的 stamp 与版本缓存',
    () => _launcherScenario(windows: false),
    testOn: '!windows',
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

void _launcherScenario({required bool windows}) {
  final String? realSdk = Platform.environment['FLUTTER_ROOT'];
  expect(realSdk, isNotNull, reason: 'flutter test 环境必须带 FLUTTER_ROOT');
  final String repoRoot = Directory('..').absolute.path.replaceAll('\\', '/');
  final Directory tmp = Directory.systemTemp.createTempSync('sdk_git_env_');
  addTearDown(() => tmp.deleteSync(recursive: true));
  final String root = tmp.resolveSymbolicLinksSync().replaceAll('\\', '/');
  final String sdk = '$root/sdk';
  final String other = '$root/other';

  // 子进程环境：父进程里的 git 仓库变量一个都不带（本测试自己控制它们）。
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

  // 补丁集：版本目录名就是 SDK 的 frameworkVersion。
  final List<File> patches =
      Directory('$repoRoot/ci/patches/flutter-sdk')
          .listSync(recursive: true)
          .whereType<File>()
          .where((File f) => f.path.endsWith('.patch'))
          .toList()
        ..sort((File a, File b) => a.path.compareTo(b.path));
  final Set<String> versionDirs = <String>{
    for (final File p in patches)
      p.parent.uri.pathSegments.lastWhere((String s) => s.isNotEmpty),
  };
  expect(
    versionDirs,
    hasLength(1),
    reason: 'ci/patches/flutter-sdk 下应只有一个版本目录：$versionDirs',
  );
  final String version = versionDirs.single;
  final Set<String> touched = <String>{
    for (final File p in patches)
      for (final RegExpMatch m in RegExp(
        r'^\+\+\+ b/(\S+)',
        multiLine: true,
      ).allMatches(p.readAsStringSync()))
        m.group(1)!,
  };
  expect(
    touched,
    containsAll(<String>[
      'bin/flutter.bat',
      'bin/internal/shared.bat',
      'bin/internal/shared.sh',
    ]),
    reason: '启动脚本补丁（BUG-5789）不在 ci/patches/flutter-sdk/$version/ 里',
  );

  // 1. 假 SDK：启动脚本 + 补丁点名的文件，取自真 SDK 的 HEAD。
  final Set<String> files = <String>{
    '.gitattributes',
    'bin/flutter',
    'bin/dart',
    'bin/flutter.bat',
    'bin/dart.bat',
    'bin/internal/shared.sh',
    'bin/internal/shared.bat',
    'bin/internal/update_engine_version.sh',
    'bin/internal/update_engine_version.ps1',
    'bin/internal/update_dart_sdk.sh',
    'bin/internal/update_dart_sdk.ps1',
    'bin/internal/exit_with_errorlevel.bat',
    'bin/internal/engine.version',
    ...touched,
  };
  for (final String rel in files) {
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
    File('$sdk/$rel')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }
  File('$sdk/packages/flutter_tools/bin/flutter_tools.dart')
    ..createSync(recursive: true)
    ..writeAsStringSync('void main() {}\n');
  File(
    '$sdk/packages/flutter_tools/pubspec.yaml',
  ).writeAsStringSync('name: flutter_tools\n');
  // pubspec.lock 比 pubspec.yaml 新，否则启动脚本每次都判工具快照过期。
  File('$sdk/packages/flutter_tools/pubspec.lock')
    ..writeAsStringSync('packages: {}\n')
    ..setLastModifiedSync(DateTime.now().add(const Duration(seconds: 2)));
  if (!windows) {
    ok(
      run('sh', <String>[
        '-c',
        r'chmod +x "$@"',
        'sh',
        '$sdk/bin/flutter',
        '$sdk/bin/dart',
        '$sdk/bin/internal/shared.sh',
        '$sdk/bin/internal/update_engine_version.sh',
        '$sdk/bin/internal/update_dart_sdk.sh',
      ]),
      'chmod',
    );
  }
  ok(git(sdk, <String>['init', '-q', '-b', 'main']), 'git init sdk');
  ok(git(sdk, <String>['add', '-A']), 'git add sdk');
  ok(git(sdk, <String>['commit', '-q', '-m', 'sdk']), 'git commit sdk');
  final String sdkHead =
      (git(sdk, <String>['rev-parse', 'HEAD']).stdout as String).trim();

  // 另一个仓库：git 导出的 GIT_DIR / GIT_WORK_TREE 指向它。
  Directory(other).createSync();
  File('$other/x').writeAsStringSync('x\n');
  ok(git(other, <String>['init', '-q', '-b', 'main']), 'git init other');
  ok(git(other, <String>['add', '-A']), 'git add other');
  ok(git(other, <String>['commit', '-q', '-m', 'other']), 'git commit other');
  final String otherHead =
      (git(other, <String>['rev-parse', 'HEAD']).stdout as String).trim();
  final Map<String, String> callerGit = <String, String>{
    'GIT_DIR': '$other/.git',
    'GIT_WORK_TREE': other,
  };

  // bin/cache：引擎版本已就位（不下载 Dart SDK），版本缓存先放一份供补丁脚本认版本。
  final String cache = '$sdk/bin/cache';
  final String engine = File(
    '$sdk/bin/internal/engine.version',
  ).readAsStringSync().trim();
  File('$cache/engine-dart-sdk.stamp')
    ..createSync(recursive: true)
    ..writeAsStringSync(windows ? '$engine\r\n' : '$engine\n');
  final File versionJson = File('$cache/flutter.version.json')
    ..writeAsStringSync('{"frameworkVersion": "$version"}\n');
  final File stamp = File('$cache/flutter_tools.stamp');

  // 2. 打补丁：与 bootstrap / CI 同一个脚本。
  ProcessResult applyPatches() => run(
    'sh',
    <String>[
      '-c',
      r'bash "$@"',
      'sh',
      '$repoRoot/ci/apply-flutter-sdk-patches.sh',
    ],
    extra: <String, String>{'FLUTTER_ROOT': sdk},
  );
  ok(applyPatches(), 'ci/apply-flutter-sdk-patches.sh');
  final Map<String, (String, DateTime)> patched = <String, (String, DateTime)>{
    for (final String rel in touched)
      rel: (
        File('$sdk/$rel').readAsStringSync(),
        File('$sdk/$rel').lastModifiedSync(),
      ),
  };
  for (final String rel in touched.where((String r) => r.endsWith('.bat'))) {
    final String text = patched[rel]!.$1;
    expect(
      text,
      contains('git rev-parse --local-env-vars'),
      reason: '$rel 没打上启动脚本补丁',
    );
    expect(
      RegExp(r'(?<!\r)\n').hasMatch(text),
      isFalse,
      reason: '$rel 打完补丁有 LF 行尾：批处理必须保持 CR LF',
    );
  }
  final ProcessResult again = applyPatches();
  ok(again, 'ci/apply-flutter-sdk-patches.sh（重跑）');
  expect(
    again.stdout as String,
    contains('Flutter SDK patches up to date'),
    reason: '重跑必须认出 SDK 已是目标状态：${again.stdout}',
  );
  for (final String rel in touched) {
    expect(
      File('$sdk/$rel').lastModifiedSync(),
      patched[rel]!.$2,
      reason: '重跑改写了 $rel',
    );
  }

  // 3. 探针 dart：编译成 SDK 自带 dart 的位置。
  final String probeSrc = '$root/probe.dart';
  File(probeSrc).writeAsStringSync(_probeSource(version));
  final String realDart =
      '$realSdk/bin/cache/dart-sdk/bin/dart${windows ? '.exe' : ''}';
  final String probeExe = '$cache/dart-sdk/bin/dart${windows ? '.exe' : ''}';
  Directory('$cache/dart-sdk/bin').createSync(recursive: true);
  ok(
    run(realDart, <String>['compile', 'exe', probeSrc, '-o', probeExe]),
    'dart compile exe 探针',
  );

  final File log = File('$sdk/probe.log');
  List<String> launch(
    String bin,
    List<String> args, [
    Map<String, String> extra = const <String, String>{},
  ]) {
    if (log.existsSync()) log.deleteSync();
    final ProcessResult r = windows
        ? run('cmd', <String>[
            '/c',
            '$sdk/bin/$bin.bat'.replaceAll('/', '\\'),
            ...args,
          ], extra: extra)
        : run('$sdk/bin/$bin', args, extra: extra);
    ok(r, '$bin ${args.join(' ')}');
    return log.existsSync() ? log.readAsLinesSync() : <String>[];
  }

  // 4a. 干净环境：建好工具快照、stamp 与版本缓存（SDK 自己的 HEAD）。
  final List<String> first = launch('flutter', <String>['--version']);
  expect(
    first,
    contains('training <unset> <unset>'),
    reason: '首次运行应重建工具（训练运行）：$first',
  );
  expect(stamp.readAsStringSync(), contains(sdkHead));
  expect(versionJson.readAsStringSync(), contains(sdkHead));
  final List<int> stampBytes = stamp.readAsBytesSync();
  final List<int> versionBytes = versionJson.readAsBytesSync();

  // 4b. 带另一个仓库的 GIT_DIR / GIT_WORK_TREE：不重建、不改写，工具看不到变量。
  final List<String> hooked = launch('flutter', <String>[
    '--version',
  ], callerGit);
  expect(hooked, <String>[
    'tool <unset> <unset>',
  ], reason: '带 GIT_DIR 的 flutter 不该重建工具，工具进程也不该看到调用方的 git 变量');
  expect(
    stamp.readAsBytesSync(),
    stampBytes,
    reason:
        'flutter_tools.stamp 被改写（${stamp.readAsStringSync()}；另一个仓库 HEAD $otherHead）',
  );
  expect(
    versionJson.readAsBytesSync(),
    versionBytes,
    reason: 'flutter.version.json 被改写：${versionJson.readAsStringSync()}',
  );

  // 4c. 版本缓存不在时（被别的原因删掉），带 GIT_DIR 跑写回的也必须是 SDK 的 HEAD。
  versionJson.deleteSync();
  launch('flutter', <String>['--version'], callerGit);
  expect(
    versionJson.readAsStringSync(),
    allOf(contains(sdkHead), isNot(contains(otherHead))),
    reason: '版本缓存按调用方仓库重算了',
  );
  expect(stamp.readAsBytesSync(), stampBytes);

  // 4d. dart：管理 SDK 的步骤不受影响，起的程序仍拿到调用方的变量。
  final List<String> dart = launch('dart', <String>['probe-run'], callerGit);
  expect(dart, <String>[
    'dart $other/.git $other',
  ], reason: 'dart 起的程序应原样拿到调用方的 GIT_DIR / GIT_WORK_TREE');
  expect(stamp.readAsBytesSync(), stampBytes);
}

/// 假 SDK 自带 dart 的探针。按参数认身份：`pub …`（重建时的 pub upgrade）、
/// `--snapshot=…`（app-jit 训练运行）、`…flutter_tools.snapshot`（flutter 工具）、
/// 其余（`dart` 起的用户程序）。训练运行与工具运行照 flutter_tools 的
/// `FlutterVersion`：版本缓存不在就在 FLUTTER_ROOT 里问 git、写回缓存。
String _probeSource(String version) =>
    '''
import 'dart:io';

void main(List<String> args) {
  final Map<String, String> env = Platform.environment;
  final String root = env['FLUTTER_ROOT']!.replaceAll(r'\\', '/');
  String role = 'dart';
  if (args.isNotEmpty && args.first == 'pub') {
    role = 'pub';
  } else if (args.any((String a) => a.startsWith('--snapshot='))) {
    role = 'training';
  } else if (args.any((String a) => a.endsWith('flutter_tools.snapshot'))) {
    role = 'tool';
  }
  String seen(String name) => (env[name] ?? '<unset>').replaceAll(r'\\', '/');
  File('\$root/probe.log').writeAsStringSync(
    '\$role \${seen('GIT_DIR')} \${seen('GIT_WORK_TREE')}\\n',
    mode: FileMode.append,
  );
  if (role == 'training' || role == 'tool') {
    final File cache = File('\$root/bin/cache/flutter.version.json');
    if (!cache.existsSync()) {
      final ProcessResult head = Process.runSync('git', <String>[
        'log',
        '-n',
        '1',
        '--pretty=format:%H',
      ], workingDirectory: root);
      cache.writeAsStringSync(
        '{"frameworkVersion": "$version", '
        '"frameworkRevision": "\${(head.stdout as String).trim()}"}\\n',
      );
    }
  }
  if (role == 'training') {
    final String snapshot = args
        .firstWhere((String a) => a.startsWith('--snapshot='))
        .substring('--snapshot='.length)
        .replaceAll('"', '');
    File(snapshot).writeAsStringSync('probe snapshot\\n');
  }
}
''';
