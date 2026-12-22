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

Map<String, String> _packageRoots(String repo) => <String, String>{
  'package:fushi/': 'fushi/lib/',
  for (final Directory dir in Directory(
    '$repo/packages',
  ).listSync().whereType<Directory>())
    if (Directory('${dir.path}/lib').existsSync())
      'package:${_name(dir.path)}/': 'packages/${_name(dir.path)}/lib/',
};

String _name(String path) => path.replaceAll(r'\', '/').split('/').last;

/// 仓库内的直接依赖；条件 import 的每个分支都算（宁可多算）。
Iterable<String> _dependencies(
  String repo,
  String file,
  Map<String, String> roots,
) sync* {
  final String source = File('$repo/$file').readAsStringSync();
  for (final RegExpMatch directive in _directive.allMatches(source)) {
    for (final RegExpMatch match in _uri.allMatches(directive[1]!)) {
      final String uri = match[1]!;
      String? target;
      for (final MapEntry<String, String> root in roots.entries) {
        if (uri.startsWith(root.key)) {
          target = root.value + uri.substring(root.key.length);
        }
      }
      if (target == null && !uri.contains(':')) {
        target = Uri.parse(file).resolve(uri).path;
      }
      if (target != null && File('$repo/$target').existsSync()) yield target;
    }
  }
}

/// 从 [entry]（相对仓库根）经 import / export / part 可达的文件 → 把它带进来的那个文件
/// （入口为 null）。[repo] 是仓库根目录。
Map<String, String?> reachableDartFiles(String entry, {required String repo}) {
  final Map<String, String> roots = _packageRoots(repo);
  final Map<String, String?> parent = <String, String?>{entry: null};
  final List<String> queue = <String>[entry];
  for (int i = 0; i < queue.length; i++) {
    for (final String next in _dependencies(repo, queue[i], roots)) {
      if (parent.containsKey(next)) continue;
      parent[next] = queue[i];
      queue.add(next);
    }
  }
  return parent;
}
