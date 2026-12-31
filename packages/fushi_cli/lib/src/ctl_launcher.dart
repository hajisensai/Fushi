import 'dart:io';

import 'package:path/path.dart' as p;

/// 显式指定 app 可执行文件（或 macOS 的 `.app` 包）的环境变量。
const String kFushiAppEnv = 'FUSHI_APP';

/// 启动 app 进程的钩子（测试注入；生产走 [startDetachedProcess]）。
typedef CtlProcessStarter =
    Future<void> Function(String executable, List<String> arguments);

Future<void> startDetachedProcess(
  String executable,
  List<String> arguments,
) async {
  await Process.start(
    executable,
    arguments,
    mode: ProcessStartMode.detached,
    workingDirectory: p.dirname(executable),
  );
}

/// 本机的默认安装根（app 直接放在里面的目录）：Windows 安装包
/// `DefaultDirName={localappdata}\Fushi`；macOS `/Applications` 与 `~/Applications`；
/// Linux 没有约定位置。
///
/// 写死的系统目录只出现在这里，环境变量盖不住它——测试一律经 `installRoots` 换掉整份
/// 列表，否则结果取决于那台机器装没装 Fushi（守卫 `app_install_roots_guard_test.dart`）。
List<String> defaultFushiAppInstallRoots({
  required Map<String, String> environment,
  required String operatingSystem,
}) {
  switch (operatingSystem) {
    case 'windows':
      final String? local = environment['LOCALAPPDATA'];
      return <String>[
        if (local != null && local.isNotEmpty) p.windows.join(local, 'Fushi'),
      ];
    case 'macos':
      final String? home = environment['HOME'];
      return <String>[
        '/Applications',
        if (home != null && home.isNotEmpty) p.posix.join(home, 'Applications'),
      ];
    default:
      return const <String>[];
  }
}

/// 按优先级列出 app 可能所在的位置（不判断存在性）。
///
/// 1. `--app` / `FUSHI_APP`；
/// 2. CLI 可执行文件的同级目录——安装包把 `fushi_cli` 放在 `fushi(.exe)` 旁边；
/// 3. [installRoots]（缺省 [defaultFushiAppInstallRoots]）里的 app：macOS 是
///    `fushi.app` / `Fushi.app`，其余平台是可执行文件本身。
List<String> fushiAppCandidates({
  required Map<String, String> environment,
  required String operatingSystem,
  required String cliExecutable,
  String? explicitPath,
  List<String>? installRoots,
}) {
  final List<String> out = <String>[];
  void add(String? value) {
    final String? v = value?.trim();
    if (v != null && v.isNotEmpty && !out.contains(v)) out.add(v);
  }

  add(explicitPath);
  add(environment[kFushiAppEnv]);
  final p.Context path = operatingSystem == 'windows' ? p.windows : p.posix;
  final String binary = operatingSystem == 'windows' ? 'fushi.exe' : 'fushi';
  // macOS 上 CLI 随包放在 `<bundle>.app/Contents/MacOS/` 时，同级就是 app 本体。
  add(path.join(path.dirname(cliExecutable), binary));
  final List<String> installedNames = operatingSystem == 'macos'
      ? const <String>['fushi.app', 'Fushi.app']
      : <String>[binary];
  for (final String root
      in installRoots ??
          defaultFushiAppInstallRoots(
            environment: environment,
            operatingSystem: operatingSystem,
          )) {
    for (final String name in installedNames) {
      add(path.join(root, name));
    }
  }
  return out;
}

/// 第一个真实存在的候选；都不存在返回 null。
Future<String?> locateFushiApp({
  required Map<String, String> environment,
  required String operatingSystem,
  required String cliExecutable,
  String? explicitPath,
  List<String>? installRoots,
}) async {
  for (final String candidate in fushiAppCandidates(
    environment: environment,
    operatingSystem: operatingSystem,
    cliExecutable: cliExecutable,
    explicitPath: explicitPath,
    installRoots: installRoots,
  )) {
    // 不能拿 CLI 自己当 app 拉起（同级候选名与 CLI 重名时会死循环）。
    if (p.equals(candidate, cliExecutable)) continue;
    if (candidate.endsWith('.app')) {
      if (await Directory(candidate).exists()) return candidate;
      continue;
    }
    if (await File(candidate).exists()) return candidate;
  }
  return null;
}

/// 拉起 app，不等它就绪（就绪由调用方轮询发现文件判定）。macOS 的 `.app` 包走
/// `open`，让 LaunchServices 按普通双击的方式启动（单实例、Dock 图标都对）。
Future<void> launchFushiApp(
  String appPath, {
  required String operatingSystem,
  CtlProcessStarter starter = startDetachedProcess,
}) async {
  if (operatingSystem == 'macos' && appPath.endsWith('.app')) {
    await starter('open', <String>[appPath]);
    return;
  }
  await starter(appPath, const <String>[]);
}
