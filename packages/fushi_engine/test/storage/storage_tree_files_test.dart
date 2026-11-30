import 'dart:io';

import 'package:fushi_engine/storage/storage_tree_walk.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// [treeFilesSync] 给容量整理用的逐文件明细：大小、修改与访问时刻都来自同一次 stat，
/// 子目录里的文件也在里面（调用方按需只取第一层）。
void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('fushi_tree_files');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('逐文件给出大小、修改时刻与访问时刻，子目录也走到', () {
    final File top = File(p.join(root.path, 'a.bin'))
      ..writeAsBytesSync(List<int>.filled(10, 1));
    final File nested = File(p.join(root.path, 'sub', 'b.bin'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(List<int>.filled(3, 1));
    final DateTime old = DateTime(2001, 2, 3);
    top
      ..setLastModifiedSync(old)
      ..setLastAccessedSync(old);

    final Map<String, StorageFileEntry> byPath = <String, StorageFileEntry>{
      for (final StorageFileEntry e in treeFilesSync(root.path)) e.path: e,
    };

    expect(byPath.keys, unorderedEquals(<String>[top.path, nested.path]));
    expect(byPath[top.path]!.bytes, 10);
    expect(byPath[nested.path]!.bytes, 3);
    expect(byPath[top.path]!.modified, top.statSync().modified);
    expect(byPath[top.path]!.accessed, top.statSync().accessed);
    expect(byPath[top.path]!.accessed.year, 2001);
  });

  test('根不在时是空表', () {
    expect(treeFilesSync(p.join(root.path, 'missing')), isEmpty);
  });
}
