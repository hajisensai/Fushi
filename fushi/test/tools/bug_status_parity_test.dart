// `tool/bug.dart` 的 statusIcons 与 `tool/bug_feedback_sync.mjs` 的 parseBugFile 判
// 「① 修没修完」是同一条口径（还有一行 `[ ] ①` 就不算修完），两份实现分别用 Dart 与 JS 写。
// 对齐不靠注释：两边各自跑同一份样本 `tool/bug_status_samples.json`，结论都必须等于样本里的
// `fix`（JS 侧在 services/leaderboard/test/feedback_repo_bugs.test.js）。
//
// ignore_for_file: always_use_package_imports

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../../tool/bug.dart' as bug;

/// 从当前 cwd 向上找含 docs/BUGS.md 的仓库根。
Directory _repoRoot() {
  Directory dir = Directory.current;
  for (int i = 0; i < 6; i++) {
    if (File('${dir.path}/docs/BUGS.md').existsSync()) return dir;
    final Directory parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  fail('找不到含 docs/BUGS.md 的仓库根（从 ${Directory.current.path} 向上）');
}

/// statusIcons 的 ① 列图标换成样本口径。
String _fixState(String icon) => switch (icon) {
  '✅' => 'done',
  '🚧' => 'open',
  '—' => 'record',
  _ => 'unknown($icon)',
};

void main() {
  test('statusIcons 与 parseBugFile 对同一批样本给出同一个 ① 结论', () {
    final File file = File('${_repoRoot().path}/tool/bug_status_samples.json');
    final Map<String, Object?> doc =
        jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    final List<Map<String, Object?>> samples =
        (doc['samples']! as List<Object?>).cast<Map<String, Object?>>();
    expect(samples, isNotEmpty);
    for (final Map<String, Object?> s in samples) {
      final (String fixIcon, String _) = bug.statusIcons(s['text']! as String);
      expect(_fixState(fixIcon), s['fix'], reason: s['name']! as String);
    }
  });
}
