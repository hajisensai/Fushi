// 守卫：引用根注册表的库，后台计算一律经 `runIsolateWithRoots`。
//
// `Isolate.run` / `compute` 起的 isolate 静态字段全新，`rootRegistry` 没登记：闭包里一碰
// 路径列换算就抛 StateError（第 3 批 D2-core 复审第 5 轮，`BookContentRecovery._scanMissing`
// 在后台 isolate 里解析 `extract_dir`，云书恢复整段失败）。按库（文件 + 它的 part）判：库里
// 任一处用了 `rootRegistry.`，就不得出现裸 `Isolate.run` 与两参 `compute(fn, message)`。
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final RegExp _usesRegistry = RegExp(r'\brootRegistry\.');
final RegExp _bareIsolate = RegExp(
  r'\bIsolate\.run\b|(?<![\w.])compute\(\s*\w+\s*,',
);
final RegExp _partOf = RegExp(r"^part of '([^']+)';", multiLine: true);

List<String> _libDirs(String repo) => <String>[
  p.join(repo, 'fushi', 'lib'),
  for (final FileSystemEntity e in Directory(
    p.join(repo, 'packages'),
  ).listSync())
    if (e is Directory && Directory(p.join(e.path, 'lib')).existsSync())
      p.join(e.path, 'lib'),
];

void main() {
  test('引用 rootRegistry 的库不直接 Isolate.run / compute', () {
    final String repo = p.normalize(p.join(Directory.current.path, '..', '..'));
    final Map<String, String> text = <String, String>{};
    for (final String dir in _libDirs(repo)) {
      for (final FileSystemEntity e in Directory(
        dir,
      ).listSync(recursive: true)) {
        if (e is File &&
            e.path.endsWith('.dart') &&
            !e.path.endsWith('.g.dart')) {
          text[p.normalize(e.path)] = e.readAsStringSync();
        }
      }
    }
    expect(text.length, greaterThan(1000), reason: '仓库布局变了，守卫扫不到源码');

    final Map<String, List<String>> libraries = <String, List<String>>{};
    text.forEach((String path, String source) {
      final RegExpMatch? m = _partOf.firstMatch(source);
      final String library = m == null
          ? path
          : p.normalize(p.join(p.dirname(path), m.group(1)));
      libraries.putIfAbsent(library, () => <String>[]).add(path);
    });

    final String registryFile = p.normalize(
      p.join(
        repo,
        'packages',
        'fushi_core',
        'lib',
        'src',
        'storage',
        'root_registry.dart',
      ),
    );
    final List<String> offenders = <String>[];
    libraries.forEach((String library, List<String> members) {
      if (!members.any((String m) => _usesRegistry.hasMatch(text[m]!))) return;
      for (final String m in members) {
        if (m == registryFile) continue;
        final List<String> lines = text[m]!.split('\n');
        for (int i = 0; i < lines.length; i++) {
          final String line = lines[i].trimLeft();
          if (line.startsWith('//')) continue;
          if (_bareIsolate.hasMatch(line)) {
            offenders.add('${p.relative(m, from: repo)}:${i + 1}');
          }
        }
      }
    });
    expect(
      offenders,
      isEmpty,
      reason: '这些库引用了 rootRegistry，后台计算要经 runIsolateWithRoots（子 isolate 没登记根）',
    );
  });
}
