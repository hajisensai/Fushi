// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/bin/**
// tests-for-changes: packages/*/*
// M2a（第 3 批架构重构 §3.10 前半）：Mihon / Aniyomi 源偏好以 Drift
// `manga_source_preferences` 为唯一真值，读路径走本连接的内存快照
// （`FushiDatabase.getMangaSourcePreferences`）。快照的失效只挂在一个写闸门
// `_writeMangaSourcePreferences` 上；任何绕过闸门写这张表的新写法都会让缓存过期，
// 扩展从此读不到库里的新值（等于重新引入 BUG-3520 那类「库改了宿主看不到」）。
//
// 本守卫不枚举写法（`into(...)` / `x.into(x.表)` / `表.insertOnConflictUpdate` /
// `表.deleteWhere` / `managers.表.delete()` / batch……写法永远列不全），而是按
// 「引用」收口：
// 1. 库代码里只有 `database_library.part.dart`（加上生成的 `database.g.dart`）可以
//    出现表 getter `mangaSourcePreferences` 与生成类型 `$MangaSourcePreferencesTable*`，
//    别的文件一出现就红——拿不到表对象，就写不了这张表；
// 2. 在这个文件内部，除了纯读的 `select(mangaSourcePreferences)` /
//    `selectOnly(mangaSourcePreferences)`，每一处对这张表的引用都必须落在闸门调用的
//    实参区间里；
// 3. 任何库代码都不以原始 SQL 写这张表（还原备份那条路径用的是另开的连接、
//    表名是变量，不在此列——恢复后整代连接换新，缓存随旧连接丢弃）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/source_guard.dart';

const String _repositoryRoot = '..';
const String _gate = '_writeMangaSourcePreferences';

/// 唯一允许拿这张表对象的手写文件。
const String _ownerSuffix =
    'packages/fushi_core/lib/src/database/database_library.part.dart';

/// 唯一允许出现这张表对象的生成文件。
const String _generatedSuffix =
    'packages/fushi_core/lib/src/database/database.g.dart';

/// 表 getter（含 `managers.mangaSourcePreferences`、`x.mangaSourcePreferences`）与
/// 生成的表类型 / manager 类型（`$MangaSourcePreferencesTable`、
/// `$$MangaSourcePreferencesTableTableManager`……）。
final RegExp _tableReference = RegExp(
  r'(?<![\w$])mangaSourcePreferences(?![\w$])|\$MangaSourcePreferencesTable',
);

/// 表 getter 本身。
final RegExp _tableGetter = RegExp(
  r'(?<![\w$])mangaSourcePreferences(?![\w$])',
);

/// 纯读入口：实参只有这张表本身。
final RegExp _readOnlyCall = RegExp(
  r'^(select|selectOnly)\(\s*mangaSourcePreferences\s*,?\s*\)$',
);

/// 原始 SQL 写这张表。
final RegExp _rawSqlWrite = RegExp(
  r'(?:INSERT|REPLACE)\b[^;]*?\bINTO\s+manga_source_preferences\b|'
  r'DELETE\s+FROM\s+manga_source_preferences\b|'
  r'UPDATE\s+manga_source_preferences\b',
  caseSensitive: false,
);

Iterable<File> _libraryDartFiles() sync* {
  final List<Directory> roots = <Directory>[
    Directory('$_repositoryRoot/fushi/lib'),
    for (final Directory package in Directory(
      '$_repositoryRoot/packages',
    ).listSync().whereType<Directory>()) ...<Directory>[
      Directory('${package.path}/lib'),
      Directory('${package.path}/bin'),
    ],
  ].where((Directory dir) => dir.existsSync()).toList();
  for (final Directory root in roots) {
    for (final FileSystemEntity entity in root.listSync(recursive: true)) {
      if (entity is! File) continue;
      if (!entity.path.endsWith('.dart')) continue;
      yield entity;
    }
  }
}

String _normalized(String path) => path.replaceAll(r'\', '/');

int _lineOf(String src, int offset) =>
    '\n'.allMatches(src.substring(0, offset)).length + 1;

/// [src] 里所有闸门调用的 `[start, end)` 区间。
List<(int, int)> _gateCalls(String src) {
  final String code = maskCommentsAndStrings(src);
  final List<(int, int)> calls = <(int, int)>[];
  int from = 0;
  while (true) {
    final int at = code.indexOf('$_gate(', from);
    if (at < 0) break;
    // 闸门的定义本身（`Future<T> _writeMangaSourcePreferences<T>(`）名字后紧跟的是
    // `<`，这里只会命中调用；取名字后第一个实参位置所在的调用。
    final EnclosingCall call = enclosingCall(src, at + _gate.length + 1);
    expect(call.name, endsWith(_gate));
    calls.add((call.start, call.end));
    from = at + _gate.length;
  }
  return calls;
}

/// [index] 所在的最内层调用；不在任何调用的实参里（例如
/// `mangaSourcePreferences.deleteWhere(...)` 的接收者）时返回 null。
EnclosingCall? _enclosingCallOrNull(String code, String src, int index) {
  int depth = 0;
  for (int i = index - 1; i >= 0; i--) {
    final String c = code[i];
    if (c == ')') depth++;
    if (c == '(') {
      if (depth == 0) return enclosingCall(src, index);
      depth--;
    }
  }
  return null;
}

/// 引用是否恰好是 `select(表)` / `selectOnly(表)` 的唯一实参（且表前无限定）。
bool _isReadOnly(String code, String src, RegExpMatch match) {
  if (!_tableGetter.hasMatch(match.group(0)!)) return false;
  if (match.start > 0 && code[match.start - 1] == '.') return false;
  final EnclosingCall? call = _enclosingCallOrNull(code, src, match.start);
  if (call == null) return false;
  return _readOnlyCall.hasMatch(code.substring(call.start, call.end));
}

/// 所有者文件里既不是纯读、也不在闸门实参区间里的表引用。
List<String> _ungatedReferences(String src) {
  final String code = maskCommentsAndStrings(src);
  final List<(int, int)> gates = _gateCalls(src);
  final List<String> offenders = <String>[];
  for (final RegExpMatch match in _tableReference.allMatches(code)) {
    final bool gated = gates.any(
      ((int, int) range) => match.start >= range.$1 && match.end <= range.$2,
    );
    if (gated || _isReadOnly(code, src, match)) continue;
    offenders.add('${_lineOf(src, match.start)} ${match.group(0)}');
  }
  return offenders;
}

/// 一个文件的全部违规：所有者文件逐处核对闸门，生成文件放行，其余文件见引用即红。
List<String> _offendersIn(String path, String src) {
  final String normalized = _normalized(path);
  if (normalized.endsWith(_generatedSuffix)) return const <String>[];
  if (normalized.endsWith(_ownerSuffix)) {
    return <String>[
      for (final String hit in _ungatedReferences(src)) '$path:$hit',
    ];
  }
  final String code = maskCommentsAndStrings(src);
  return <String>[
    for (final RegExpMatch match in _tableReference.allMatches(code))
      '$path:${_lineOf(src, match.start)} ${match.group(0)}'
          '（表对象只许出现在 $_ownerSuffix）',
  ];
}

void main() {
  test('manga_source_preferences 的表对象只在所有者文件里出现，且写入都过闸门', () {
    final List<String> offenders = <String>[];
    bool sawOwner = false;
    int ownerReferences = 0;
    for (final File file in _libraryDartFiles()) {
      final String src = file.readAsStringSync();
      if (_normalized(file.path).endsWith(_ownerSuffix)) {
        sawOwner = true;
        ownerReferences += _tableGetter
            .allMatches(maskCommentsAndStrings(src))
            .length;
      }
      offenders.addAll(_offendersIn(file.path, src));
    }
    // 反空转：所有者文件在，且读 + upsert / clear / 卸载扩展四处引用至少都在。
    expect(sawOwner, isTrue);
    expect(ownerReferences, greaterThanOrEqualTo(4));
    expect(
      offenders,
      isEmpty,
      reason:
          '写 manga_source_preferences 必须包在 $_gate(...) 里、且只在 '
          '$_ownerSuffix 里拿表对象，否则 getMangaSourcePreferences 的内存快照不会失效',
    );
  });

  group('守卫本身不是摆设', () {
    const String ownerPath = '/repo/$_ownerSuffix';
    const String foreignPath = '/repo/fushi/lib/src/sync/foo.dart';

    String ownerWith(String body) =>
        '''
part of 'database.dart';
extension on FushiDatabase {
  Future<T> $_gate<T>(Future<T> Function() write) async => write();
  $body
}
''';

    test('所有者文件里闸门内的写入与纯读放行', () {
      final String src = ownerWith('''
  Future<void> a(Object p) =>
      $_gate(() => into(mangaSourcePreferences).insertOnConflictUpdate(p));
  Future<void> b() => $_gate(() => delete(mangaSourcePreferences).go());
  Future<List<Object>> c() => (select(mangaSourcePreferences)..limit(1)).get();
  Future<List<Object>> d() => selectOnly(mangaSourcePreferences).get();
''');
      expect(_offendersIn(ownerPath, src), isEmpty);
    });

    for (final String write in <String>[
      'x.into(x.mangaSourcePreferences).insert(p)',
      'into(mangaSourcePreferences).insert(p)',
      'mangaSourcePreferences.insertOnConflictUpdate(p)',
      "mangaSourcePreferences.deleteWhere((t) => t.sourceId.equals('1'))",
      'managers.mangaSourcePreferences.delete()',
      'batch((b) => b.insert(mangaSourcePreferences, p))',
      'select(this.mangaSourcePreferences).get()',
      'delete(this.mangaSourcePreferences).go()',
      'b.insertAll(this.mangaSourcePreferences, <Object>[p])',
    ]) {
      test('所有者文件里闸门外的引用即红：$write', () {
        final String src = ownerWith('Future<void> w(Object p) => $write;');
        expect(_offendersIn(ownerPath, src), hasLength(1));
      });
    }

    for (final String write in <String>[
      'database.into(database.mangaSourcePreferences).insert(x);',
      'db.managers.mangaSourcePreferences.delete();',
      'db.delete(db.mangaSourcePreferences).go();',
      "(db.update(db.mangaSourcePreferences)..where((t) => t.sourceId.equals('1'))).write(c);",
      'db.batch((b) => b.insertAll(db.mangaSourcePreferences, rows));',
      'database.into(database!.mangaSourcePreferences).insert(x);',
      r'final $MangaSourcePreferencesTable t = db.table;',
    ]) {
      test('所有者以外的库文件出现表对象即红：$write', () {
        expect(_offendersIn(foreignPath, 'void f() { $write }'), hasLength(1));
      });
    }

    test('注释与字符串里的表名不算引用', () {
      const String src =
          "// mangaSourcePreferences\nconst String s = 'mangaSourcePreferences';";
      expect(_offendersIn(foreignPath, src), isEmpty);
    });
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
