// tests-for-changes: fushi/lib/**
// tests-for-changes: tool/**
// tests-for-changes: fushi/**
// tests-for-changes: packages/**
// tests-for-changes: packages/*/lib/**

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 源码注释里写「由 `xxx_test.dart` 守卫 / 钉住」的，那个测试文件必须真的存在。
///
/// 起因（架构重构 B1 返修）：三处注释引用了从没建过的守卫文件，读代码的人以为那条
/// 不变量有测试看着，其实没有。测试改名 / 删除后注释不跟着改也是同一类。
///
/// 按文件名（basename）查：`fushi/`、`packages/`（含 `packages/fushi_lints/`）、`tool/`
/// 下任何 `*_test.dart` 都算存在。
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
      for (final String root in <String>['.', '../packages', '../tool'])
        for (final File f in dartFilesUnder(root))
          if (f.path.endsWith('_test.dart')) f.uri.pathSegments.last,
    };
    expect(known.length, greaterThan(3000));

    final RegExp ref = RegExp(r'\b([a-z0-9_]+_test\.dart)\b');
    final Map<String, List<String>> stale = <String, List<String>>{};
    int scanned = 0;
    // app 与 packages/ 下每个包的 lib/（含 fushi_core / fushi_audio / fushi_lints），
    // 不按包名列：新加的包自动纳入。
    for (final String lib in <String>[
      'lib',
      for (final FileSystemEntity pkg in Directory('../packages').listSync())
        if (pkg is Directory && Directory('${pkg.path}/lib').existsSync())
          '${pkg.path}/lib',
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

    expect(stale, isEmpty, reason: '注释引用的测试文件不存在：建出那个测试，或把注释改成真实存在的守卫');
  });
}
