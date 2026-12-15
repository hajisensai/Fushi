import 'dart:io';

import 'package:path/path.dart' as p;

/// 跑子进程用的 Dart VM。`dart test` 下就是 [Platform.resolvedExecutable]；包测试
/// 走 `flutter test` 时它是 `flutter_tester`，配套的 VM 在同一份 Flutter SDK 的
/// `bin/cache/dart-sdk/bin/` 下，沿祖先目录找。找不到就抛错，不静默跳过。
String dartExecutable() {
  final File self = File(Platform.resolvedExecutable);
  final String name = p.basename(self.path).toLowerCase();
  if (name == 'dart' || name == 'dart.exe') return self.path;
  final String exe = Platform.isWindows ? 'dart.exe' : 'dart';
  for (
    Directory dir = self.parent;
    dir.parent.path != dir.path;
    dir = dir.parent
  ) {
    final File candidate = File(p.join(dir.path, 'dart-sdk', 'bin', exe));
    if (candidate.existsSync()) return candidate.path;
  }
  throw StateError('找不到 Dart VM：${self.path} 不是 dart，祖先目录下也没有 dart-sdk');
}
