// The import graph of this repository's Dart code, read from source text.
//
// Users: test/build/ios_import_graph_guard_test.dart (the iOS root library must not
// reach restricted implementations) and tool/gen_i18n.dart --entry (only the UI
// strings the entry's code can use). See docs/agent/ios-store-split.md.
//
// Pure dart:io (no package imports): also used by scripts run with a bare `dart`.
library;

import 'dart:io';

final RegExp _directive = RegExp(
  r'^(?:import|export|part)\s+([^;]*);',
  multiLine: true,
);
final RegExp _uri = RegExp("'([^']+)'");
final RegExp _packageUri = RegExp(r'^package:([^/]+)/(.+)$');

/// 仓库内的直接依赖；条件 import 的每个分支都算（宁可多算）。
Iterable<String> _dependencies(String repo, String file) sync* {
  final String source = File('$repo/$file').readAsStringSync();
  for (final RegExpMatch directive in _directive.allMatches(source)) {
    for (final RegExpMatch match in _uri.allMatches(directive[1]!)) {
      final String? target = _repoPath(file, match[1]!);
      if (target != null && File('$repo/$target').existsSync()) yield target;
    }
  }
}

/// [file] 里的 [uri] 指到的仓库路径。仓库内的包目录名就是包名；别的包、`dart:` 库在仓库里
/// 没有对应文件。
String? _repoPath(String file, String uri) {
  if (!uri.contains(':')) return Uri.parse(file).resolve(uri).path;
  final RegExpMatch? package = _packageUri.firstMatch(uri);
  if (package == null) return null;
  final String root = package[1] == 'fushi'
      ? 'fushi'
      : 'packages/${package[1]}';
  return '$root/lib/${package[2]}';
}

/// 从 [entry]（相对仓库根）经 import / export / part 可达的文件 → 把它带进来的那个文件
/// （入口为 null）。[repo] 是仓库根目录。
Map<String, String?> reachableDartFiles(String entry, {required String repo}) {
  final Map<String, String?> parent = <String, String?>{entry: null};
  final List<String> queue = <String>[entry];
  for (int i = 0; i < queue.length; i++) {
    for (final String next in _dependencies(repo, queue[i])) {
      if (parent.containsKey(next)) continue;
      parent[next] = queue[i];
      queue.add(next);
    }
  }
  return parent;
}
