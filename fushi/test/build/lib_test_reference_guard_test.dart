import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 源码注释里写「由 `xxx_test.dart` 守卫 / 钉住」的，那个测试文件必须真的存在。
///
/// 起因（架构重构 B1 返修）：三处注释引用了从没建过的守卫文件，读代码的人以为那条
/// 不变量有测试看着，其实没有。测试改名 / 删除后注释不跟着改也是同一类。
///
/// 按文件名（basename）查：`fushi/`、`packages/`、`tool/`、`fushi_lints/` 下任何
/// `*_test.dart` 都算存在。
void main() {
  bool skipped(String path) =>
      path.contains('/.dart_tool/') ||
      path.contains('/node_modules/') ||
      path.contains('/target/') ||
      path.contains('/.git/');

  Iterable<File> dartFilesUnder(String dir) sync* {
    final Directory d = Directory(dir);
    if (!d.existsSync()) return;
    for (final FileSystemEntity e in d.listSync(
      recursive: true,
      followLinks: false,
    )) {
      final String path = e.path.replaceAll(r'\', '/');
      if (e is File && path.endsWith('.dart') && !skipped(path)) yield e;
    }
  }

  test('lib 里提到的 *_test.dart 都真实存在', () {
    final Set<String> known = <String>{
      for (final String root in <String>[
        '.',
        '../packages',
        '../tool',
        '../fushi_lints',
      ])
        for (final File f in dartFilesUnder(root))
          if (f.path.endsWith('_test.dart')) f.uri.pathSegments.last,
    };
    expect(known.length, greaterThan(3000));

    final RegExp ref = RegExp(r'\b([a-z0-9_]+_test\.dart)\b');
    final Map<String, List<String>> stale = <String, List<String>>{};
    int scanned = 0;
    for (final String lib in <String>[
      'lib',
      '../packages/fushi_engine/lib',
      '../packages/fushi_server/lib',
    ]) {
      for (final File f in dartFilesUnder(lib)) {
        scanned++;
        final List<String> lines = f.readAsLinesSync();
        for (int i = 0; i < lines.length; i++) {
          for (final RegExpMatch m in ref.allMatches(lines[i])) {
            final String name = m[1]!;
            if (known.contains(name)) continue;
            (stale[name] ??= <String>[]).add(
              '${f.path.replaceAll(r'\', '/')}:${i + 1}',
            );
          }
        }
      }
    }
    expect(scanned, greaterThan(3000));

    // 本守卫建立时已经存在的悬空引用（文件名 → 引用它的源文件）：只许减不许增。
    // 每一条都是「注释说有守卫、实际没有」，由各自子系统补上守卫或改掉注释后删行。
    const Map<String, String> knownStale = <String, String>{
      'data_root_default_location_test.dart':
          'lib/src/storage/data_root_migrator.dart',
      'desktop_foreground_guard_main_window_test.dart':
          'lib/src/sync/desktop_foreground_guard.dart',
      'settings_default_values_test.dart':
          'lib/src/settings/settings_destination.dart',
      'srs_navigation_scope_guard_test.dart': 'lib/src/srs/srs_navigation.dart',
    };
    expect(
      <String, List<String>>{
        for (final MapEntry<String, List<String>> e in stale.entries)
          if (!knownStale.containsKey(e.key)) e.key: e.value,
      },
      isEmpty,
      reason: '注释引用的测试文件不存在：建出那个测试，或把注释改成真实存在的守卫',
    );
    for (final String name in knownStale.keys) {
      expect(
        stale.containsKey(name),
        isTrue,
        reason: '$name 已不再悬空，把它从 knownStale 里删掉',
      );
    }
  });
}
