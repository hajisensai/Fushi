import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// `OpSpec.bindRoute` / `bindRaw` 的调用点范围（架构重构 C2）。
///
/// app 的控制通道上，一个操作只有一种来路：`OpSpec.bind`——HTTP 直连与进程内调用同一份
/// 参数校验、同一道表态门、同一道可用性门（C1）。`bindRoute`（处理器自己校验参数）与
/// `bindRaw`（处理器自己读写 shelf）是给**服务端 admin API** 的：它的线上回包先于声明
/// 存在（多余的键忽略、400 文案各自写），字节流端点模型也用不了。两者只许经
/// `AdminRouteTable`（admin_wire.dart）调用；在别处再调一次，就是又开了一条绕过分发层
/// 校验的路——这里红。
void main() {
  test('bindRoute / bindRaw 只在服务端 admin 路由表里调用', () {
    final Directory repo = _repoRoot();
    const Set<String> allowed = <String>{
      'packages/fushi_server/lib/src/admin/admin_wire.dart',
    };
    final RegExp call = RegExp(r'\.bind(Route|Raw)\(');
    final List<String> violations = <String>[];
    for (final String root in <String>[
      'fushi/lib',
      'packages/fushi_cli/lib',
      'packages/fushi_engine/lib',
      'packages/fushi_server/lib',
      'packages/fushi_server/bin',
    ]) {
      final Directory dir = Directory(p.join(repo.path, root));
      if (!dir.existsSync()) continue;
      for (final FileSystemEntity f in dir.listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final String rel = p
            .relative(f.path, from: repo.path)
            .replaceAll(r'\', '/');
        if (allowed.contains(rel)) continue;
        final List<String> lines = f.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          if (lines[i].trimLeft().startsWith('//')) continue;
          if (call.hasMatch(lines[i])) {
            violations.add('$rel:${i + 1} ${lines[i].trim()}');
          }
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          'app / engine 的操作一律 OpSpec.bind；服务端 admin 端点经 '
          'AdminRouteTable.json / raw 登记。\n${violations.join('\n')}',
    );
    // 扫描真扫到了东西：允许的那个文件里确实有调用点。
    expect(
      call.allMatches(
        File(p.join(repo.path, allowed.single)).readAsStringSync(),
      ),
      hasLength(2),
    );
  });
}

Directory _repoRoot() {
  Directory dir = Directory.current.absolute;
  while (true) {
    if (Directory(p.join(dir.path, 'packages', 'fushi_cli')).existsSync() &&
        Directory(p.join(dir.path, 'fushi', 'lib')).existsSync()) {
      return dir;
    }
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError('找不到仓库根（从 ${Directory.current.path} 往上）');
    }
    dir = parent;
  }
}
