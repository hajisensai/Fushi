import 'dart:io';

import 'package:path/path.dart' as p;

import 'dart_executable.dart';

/// 用 `dart build cli` 把 `bin/fushi_server.dart` 编进 `<outDir>/bundle/`，保留不含第一方库的模板。
/// [installFushiServerCli] 按发布包布局把仓库 `native/*/prebuilt/<平台>/` 下编好的原生库拷进 `bundle/lib/`，返回可执行文件路径。
///
/// 测试要起真 fushi_server 子进程（serve 或任何离线命令）时一律用它，不要 `dart <脚本>` /
/// `dart run <脚本>`：
///
/// * sqlite3 是 native asset，JIT 子进程的映射来自 workspace 共享的
///   `.dart_tool/native_assets.yaml`（kernel service 在 package_config 旁边读它）。这份文件
///   由**最后一个** `dart run` / `dart test` 写，指向那个进程自己的
///   `$TMPDIR/dart_native_assets_*/`，该进程退出时目录随之删除。裸 `dart <脚本>` 不跑 hook、
///   只读这份共享文件；`dart run <脚本>` 先写再编，中间也会被并发的另一个 dartdev 进程改写。
///   同包里任何一个 `dart run` 子进程跑完，后面的 JIT 子进程开库就是
///   `Failed to load dynamic library '/tmp/dart_native_assets_*/lib/libsqlite3.so'`，
///   在 isolate 里未捕获、进程以 255 退出（CI 上 dict_commands_test 期望 69 实得 255）。
///   `dart build cli` 把 native assets 打进 `<outDir>/bundle/lib/`，映射属于产物自己。
/// * Windows 上 `dart run` 还会先删再复制 `.dart_tool/lib/sqlite3.dll`，而测试
///   进程自己开过库就已加载这份 DLL，删不掉，子进程直接 `PathAccessException` 退出。
///
/// 产物也正是服务端的发布形态。Rust / C++ 原生库不是 native asset，发布流程
/// （release-server.yml）把它们从 `native/*/prebuilt/` 拷进 `bundle/lib/`，服务端按
/// `<exe>/../lib/<裸名>` 定位；AOT 产物不是测试宿主，不会回退去仓库里找 prebuilt，所以这里照
/// 发布流程拷一遍。缺某个硬依赖库时命令会明确报错退出，不在这里吞掉。
Future<Directory> buildFushiServerCli(String outDir) async {
  // server-gate builds and smoke-tests this exact checkout first. Never
  // probe for a pre-existing bundle in ordinary local or package test runs.
  if (Platform.environment['FUSHI_TEST_SERVER_CLI_BUILT'] == 'true') {
    return Directory(
      p.join(_repoRoot(), 'build', 'fushi_server_linux', 'bundle'),
    );
  }
  final ProcessResult r = await Process.run(dartExecutable(), <String>[
    'build',
    'cli',
    '--target',
    p.join('bin', 'fushi_server.dart'),
    '-o',
    outDir,
  ]);
  if (r.exitCode != 0) {
    throw StateError(
      'dart build cli 失败 ${r.exitCode}:\n${r.stdout}\n${r.stderr}',
    );
  }
  return Directory(p.join(outDir, 'bundle'));
}

/// Always install a private copy before adding any first-party libraries.
/// The missing-library case must never see another test's native dependencies.
Future<String> installFushiServerCli(
  Directory template,
  String outDir, {
  bool bundlePrebuiltNativeLibs = true,
}) async {
  final String bundle = p.join(outDir, 'bundle');
  Directory(outDir).createSync(recursive: true);
  if (Platform.isWindows) {
    for (final FileSystemEntity entry in template.listSync(recursive: true)) {
      if (entry is! File) continue;
      final File dest = File(
        p.join(bundle, p.relative(entry.path, from: template.path)),
      );
      dest.parent.createSync(recursive: true);
      entry.copySync(dest.path);
    }
  } else {
    // Preserve executable modes and relative symlinks in the SDK bundle.
    final ProcessResult copy = await Process.run('cp', <String>[
      '-R',
      template.path,
      bundle,
    ]);
    if (copy.exitCode != 0) throw StateError('copy CLI bundle: ${copy.stderr}');
  }
  final String exe = p.join(
    bundle,
    'bin',
    Platform.isWindows ? 'fushi_server.exe' : 'fushi_server',
  );
  if (!File(exe).existsSync()) {
    throw StateError('dart build cli 没产出 $exe');
  }
  if (bundlePrebuiltNativeLibs) _copyPrebuiltNativeLibs(p.join(bundle, 'lib'));
  return exe;
}

void _copyPrebuiltNativeLibs(String libDir) {
  final String platformDir = Platform.isWindows
      ? 'windows-x64'
      : Platform.isMacOS
      ? 'macos'
      : 'linux-x64';
  final Directory native = Directory(p.join(_repoRoot(), 'native'));
  for (final FileSystemEntity module in native.listSync()) {
    if (module is! Directory) continue;
    final Directory prebuilt = Directory(
      p.join(module.path, 'prebuilt', platformDir),
    );
    if (!prebuilt.existsSync()) continue;
    for (final FileSystemEntity f in prebuilt.listSync()) {
      if (f is File && _isDynamicLibrary(f.path)) {
        f.copySync(p.join(libDir, p.basename(f.path)));
      }
    }
  }
}

bool _isDynamicLibrary(String path) {
  final String name = p.basename(path);
  return name.endsWith('.dll') ||
      name.endsWith('.dylib') ||
      name.endsWith('.so') ||
      name.contains('.so.');
}

/// 从包目录（`dart test` 的工作目录）向上找到仓库根（worktree 里 `.git` 是文件）。
String _repoRoot() {
  Directory dir = Directory.current.absolute;
  while (FileSystemEntity.typeSync(p.join(dir.path, '.git')) ==
      FileSystemEntityType.notFound) {
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError('从 ${Directory.current.path} 向上找不到仓库根');
    }
    dir = parent;
  }
  return dir.path;
}
