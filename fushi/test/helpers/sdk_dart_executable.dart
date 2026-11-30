import 'dart:io';

import 'package:path/path.dart' as p;

/// 与当前测试进程（`flutter_tester` 或 `dart`）同一个 SDK 的 dart 可执行文件，用来起
/// 「别的进程」。找不到就抛 [StateError]。
///
/// 可执行文件的扩展名取自正在跑的这个进程（Windows 上是 `.exe`，POSIX 上没有），不在
/// 用例文件里判平台：dist 排布器见到用例文件里的 `Platform.isWindows` 会把整个文件钉到
/// Windows 上（`fushi/tool/test_flow/dist_plan.dart` `scanSuiteRequirement`），只为一个
/// 文件名就让 POSIX 路径没人跑。
String sdkDartExecutable() {
  final String resolved = Platform.resolvedExecutable;
  final String exeName = 'dart${p.extension(resolved)}';
  if (p.basename(resolved).toLowerCase() == exeName &&
      File(resolved).existsSync()) {
    return resolved;
  }
  Directory dir = File(resolved).parent;
  for (int i = 0; i < 12; i++) {
    if (p.basename(dir.path) == 'cache') {
      final String candidate = p.join(dir.path, 'dart-sdk', 'bin', exeName);
      if (File(candidate).existsSync()) return candidate;
    }
    final Directory parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  final String? flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null && flutterRoot.isNotEmpty) {
    final String candidate = p.join(
      flutterRoot,
      'bin',
      'cache',
      'dart-sdk',
      'bin',
      exeName,
    );
    if (File(candidate).existsSync()) return candidate;
  }
  throw StateError('找不到 dart 可执行文件（resolvedExecutable=$resolved）');
}
