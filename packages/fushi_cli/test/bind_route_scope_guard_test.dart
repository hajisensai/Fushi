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
///
/// 唯一的另一处是互联 host 的字节流端点（宿主任务的上传输入 / 取产物，
/// `host_job_ops.dart`，C3）：已配对设备之间传文件，同样是模型用不了的原始端点，只能
/// `bindRaw`；JSON 端点照样 `OpSpec.bind`。
void main() {
  test('bindRoute / bindRaw 只在服务端 admin 路由表与互联字节流端点里调用', () {
    final Directory repo = _repoRoot();
    // 文件 → 调用点数（真扫到了东西，也不许在允许的文件里悄悄多开一条）。
    const Map<String, int> allowed = <String, int>{
      'packages/fushi_server/lib/src/admin/admin_wire.dart': 2,
      'packages/fushi_engine/lib/sync/host_jobs/host_job_ops.dart': 3,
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
        if (allowed.containsKey(rel)) continue;
        final List<String> lines = _maskComments(
          f.readAsStringSync(),
        ).split('\n');
        for (int i = 0; i < lines.length; i++) {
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
    for (final MapEntry<String, int> entry in allowed.entries) {
      expect(
        call.allMatches(
          _maskComments(File(p.join(repo.path, entry.key)).readAsStringSync()),
        ),
        hasLength(entry.value),
        reason: entry.key,
      );
    }
  });
}

/// 把注释换成等长空白（行号不变）：`//` 到行尾、`/* … */`；字符串里的不算注释。
String _maskComments(String src) {
  final StringBuffer out = StringBuffer();
  int i = 0;
  String? quote;
  while (i < src.length) {
    final String c = src[i];
    final String next = i + 1 < src.length ? src[i + 1] : '';
    if (quote != null) {
      out.write(c);
      if (c == r'\' && i + 1 < src.length) {
        out.write(next);
        i += 2;
        continue;
      }
      if (c == quote || c == '\n') quote = null;
      i++;
    } else if (c == '/' && next == '/') {
      while (i < src.length && src[i] != '\n') {
        out.write(' ');
        i++;
      }
    } else if (c == '/' && next == '*') {
      final int end = src.indexOf('*/', i + 2);
      final int stop = end < 0 ? src.length : end + 2;
      for (; i < stop; i++) {
        out.write(src[i] == '\n' ? '\n' : ' ');
      }
    } else {
      if (c == "'" || c == '"') quote = c;
      out.write(c);
      i++;
    }
  }
  return out.toString();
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
