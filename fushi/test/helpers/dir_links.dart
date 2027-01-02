import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 用例自己不建目录链接、它起的脚本会建（如 tool/native_crates_test.py 里的 PowerShell 用 junction 造路径别名）
/// 时先调这个：在本会话建一个 junction 再用子进程走一遍。开了 RedirectionGuard 的会话走不通（errno 448，
/// BUG-5805 / BUG-6497），这里当场说明，不用等脚本里几层之后才失败。
///
/// 调用它也就声明了 `dir-links` 能力：dist_plan.dart 从这里的 `mklink` 认出来，只把套件派给走得通 junction 的节点。
/// 其他平台没有这回事，什么也不做。
void requireDirLinks() {
  if (!Platform.isWindows) return;
  final Directory dir = Directory.systemTemp.createTempSync('dir_links_');
  final String target = p.join(dir.path, 'target');
  final String link = p.join(dir.path, 'link');
  try {
    Directory(target).createSync();
    File(p.join(target, 'seen')).writeAsStringSync('');
    final ProcessResult made = Process.runSync('cmd', <String>[
      '/c',
      'mklink',
      '/J',
      link,
      target,
    ]);
    expect(made.exitCode, 0, reason: '${made.stdout}\n${made.stderr}');
    final ProcessResult walked = Process.runSync('cmd', <String>[
      '/c',
      'type',
      p.join(link, 'seen'),
    ]);
    expect(
      walked.exitCode,
      0,
      reason: '本会话走不通 junction（缺 dir-links 能力）：${walked.stderr}',
    );
  } finally {
    if (Link(link).existsSync()) Link(link).deleteSync();
    dir.deleteSync(recursive: true);
  }
}
