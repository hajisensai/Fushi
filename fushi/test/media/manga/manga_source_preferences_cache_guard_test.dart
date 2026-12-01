// M2a（第 3 批架构重构 §3.10 前半）：Mihon / Aniyomi 源偏好以 Drift
// `manga_source_preferences` 为唯一真值，读路径走本连接的内存快照
// （`FushiDatabase.getMangaSourcePreferences`）。快照的失效只挂在一个写闸门
// `_writeMangaSourcePreferences` 上；任何绕过闸门写这张表的新写法都会让缓存过期，
// 扩展从此读不到库里的新值（等于重新引入 BUG-3520 那类「库改了宿主看不到」）。
//
// 本守卫按类钉住：
// 1. Drift DSL 对 `mangaSourcePreferences` 的每一处写入都落在闸门调用的实参里；
// 2. 任何库代码都不以原始 SQL 写这张表（还原备份那条路径用的是另开的连接、
//    表名是变量，不在此列——恢复后整代连接换新，缓存随旧连接丢弃）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/source_guard.dart';

const String _repositoryRoot = '..';
const String _gate = '_writeMangaSourcePreferences';

/// Drift DSL 的写入口（`into` / `delete` / `update` 与 batch 上的同类方法）。
final RegExp _dslWrite = RegExp(
  r'\b(into|delete|update|insert|insertAll|insertAllOnConflictUpdate|'
  r'deleteWhere|deleteAll|replace|replaceAll)\(\s*mangaSourcePreferences\b',
);

/// 原始 SQL 写这张表。
final RegExp _rawSqlWrite = RegExp(
  r'(INSERT|REPLACE)\b[^;]*?\bINTO\s+manga_source_preferences\b|'
  r'DELETE\s+FROM\s+manga_source_preferences\b|'
  r'UPDATE\s+manga_source_preferences\b',
  caseSensitive: false,
);

Iterable<File> _libraryDartFiles() sync* {
  final List<Directory> roots = <Directory>[
    Directory('$_repositoryRoot/fushi/lib'),
    ...Directory('$_repositoryRoot/packages')
        .listSync()
        .whereType<Directory>()
        .map((Directory package) => Directory('${package.path}/lib'))
        .where((Directory lib) => lib.existsSync()),
  ];
  for (final Directory root in roots) {
    for (final FileSystemEntity entity in root.listSync(recursive: true)) {
      if (entity is! File) continue;
      final String path = entity.path.replaceAll(r'\', '/');
      if (!path.endsWith('.dart') || path.endsWith('.g.dart')) continue;
      yield entity;
    }
  }
}

/// [src] 里所有闸门调用的 `[start, end)` 区间。
List<(int, int)> _gateCalls(String src) {
  final String code = maskComments(src);
  final List<(int, int)> calls = <(int, int)>[];
  int from = 0;
  while (true) {
    final int at = code.indexOf('$_gate(', from);
    if (at < 0) break;
    // 闸门的定义本身（`Future<T> _writeMangaSourcePreferences<T>(`）不带 `(` 紧跟名字，
    // 这里只会命中调用；取名字后第一个实参位置所在的调用。
    final EnclosingCall call = enclosingCall(src, at + _gate.length + 1);
    expect(call.name, _gate);
    calls.add((call.start, call.end));
    from = at + _gate.length;
  }
  return calls;
}

void main() {
  test('Drift DSL 写 manga_source_preferences 只经过读缓存的写闸门', () {
    int writes = 0;
    final List<String> offenders = <String>[];
    for (final File file in _libraryDartFiles()) {
      final String src = file.readAsStringSync();
      final String code = maskCommentsAndStrings(src);
      final List<RegExpMatch> matches = _dslWrite.allMatches(code).toList();
      if (matches.isEmpty) continue;
      final List<(int, int)> gates = _gateCalls(src);
      for (final RegExpMatch match in matches) {
        writes++;
        final bool gated = gates.any(
          ((int, int) range) =>
              match.start >= range.$1 && match.start < range.$2,
        );
        if (!gated) {
          final int line = '\n'
              .allMatches(src.substring(0, match.start))
              .length;
          offenders.add('${file.path}:${line + 1} ${match.group(0)}');
        }
      }
    }
    // 反空转：upsert / clear / 卸载扩展三处写入至少都在。
    expect(writes, greaterThanOrEqualTo(3));
    expect(
      offenders,
      isEmpty,
      reason:
          '写 manga_source_preferences 必须包在 $_gate(...) 里，'
          '否则 getMangaSourcePreferences 的内存快照不会失效',
    );
  });

  test('库代码不以原始 SQL 写 manga_source_preferences', () {
    final List<String> offenders = <String>[];
    for (final File file in _libraryDartFiles()) {
      final String src = maskComments(file.readAsStringSync());
      for (final RegExpMatch match in _rawSqlWrite.allMatches(src)) {
        offenders.add('${file.path}: ${match.group(0)}');
      }
    }
    expect(offenders, isEmpty);
  });
}
