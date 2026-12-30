import 'dart:io';

import 'package:fushi_core/storage/directory_move.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late Directory src;
  late Directory dst;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_dir_move_');
    src = Directory(p.join(tmp.path, 'src'))..createSync();
    dst = Directory(p.join(tmp.path, 'dst'));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  void write(Directory root, String rel, String text) =>
      File(p.join(root.path, rel))
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
  String read(String rel) => File(p.join(dst.path, rel)).readAsStringSync();
  bool has(String rel) => File(p.join(dst.path, rel)).existsSync();

  group('copyTreeToDisk', () {
    test('返回之前每个文件都落盘；跳过的不带；源不动', () async {
      for (int i = 0; i < 70; i++) {
        write(src, p.join('d${i % 3}', '$i'), '$i');
      }
      write(src, p.join('d0', 'no'), 'x');
      Directory(p.join(src.path, 'empty')).createSync();
      final List<String> flushed = <String>[];
      await copyTreeToDisk(
        src,
        dst,
        skip: (String path) => p.basename(path) == 'no',
        flushFile: (String path) async =>
            flushed.add(File(path).readAsStringSync()),
      );
      expect(flushed.toSet(), hasLength(70), reason: '跨了一批也一个不漏');
      expect(read(p.join('d0', '69')), '69');
      expect(has(p.join('d0', 'no')), isFalse);
      expect(Directory(p.join(dst.path, 'empty')).existsSync(), isTrue);
      expect(File(p.join(src.path, 'd0', '69')).existsSync(), isTrue);
    });

    test('落盘失败照实抛出', () async {
      write(src, 'a', 'a');
      await expectLater(
        copyTreeToDisk(
          src,
          dst,
          flushFile: (String _) async => throw const FileSystemException('EIO'),
        ),
        throwsA(isA<FileSystemException>()),
      );
    });

    test('keepModified 带上修改时间', () async {
      write(src, 'a', 'a');
      final DateTime then = DateTime(2020, 1, 2, 3, 4, 5);
      File(p.join(src.path, 'a')).setLastModifiedSync(then);
      await copyTreeToDisk(src, dst, keepModified: true);
      expect(File(p.join(dst.path, 'a')).lastModifiedSync(), then);
    });

    test('符号链接：不带 / 跟随 / 照建', () async {
      write(tmp, p.join('out', 'f'), 'linked');
      Link(p.join(src.path, 'l')).createSync(p.join(tmp.path, 'out'));

      await copyTreeToDisk(src, dst);
      expect(dst.listSync(), isEmpty);
      await copyTreeToDisk(src, dst, links: TreeLinks.follow);
      expect(read(p.join('l', 'f')), 'linked');
      expect(Link(p.join(dst.path, 'l')).existsSync(), isFalse);

      dst.deleteSync(recursive: true);
      await copyTreeToDisk(src, dst, links: TreeLinks.copy);
      expect(Link(p.join(dst.path, 'l')).targetSync(), p.join(tmp.path, 'out'));
    }, testOn: '!windows');

    // 真的不分大小写的盘在这里造不出来：让两个名字在目标上就是同一个文件。
    test('只差大小写的两个文件在目标上是同一个：抛错，不静默盖掉', () async {
      write(src, 'A.txt', 'upper');
      write(src, 'a.txt', 'lower');
      write(dst, 'A.txt', '');
      Process.runSync('ln', <String>[
        p.join(dst.path, 'A.txt'),
        p.join(dst.path, 'a.txt'),
      ]);
      await expectLater(
        copyTreeToDisk(src, dst),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        () => copyTreeToDiskSync(src, dst),
        throwsA(isA<FileSystemException>()),
      );
    }, testOn: 'linux');
  });

  test('copyTreeToDiskSync：整棵树带过去，源不动', () {
    write(src, p.join('a', 'b', 'c'), 'deep');
    Directory(p.join(src.path, 'empty')).createSync();
    copyTreeToDiskSync(src, dst);
    expect(read(p.join('a', 'b', 'c')), 'deep');
    expect(Directory(p.join(dst.path, 'empty')).existsSync(), isTrue);
    expect(src.listSync(), hasLength(2));
  });

  group('copyTreeMerging', () {
    test('只差大小写的两个文件：目标放得下就都在，不留暂存件', () async {
      write(src, 'A.txt', 'upper');
      write(src, 'a.txt', 'lower');
      await copyTreeMerging(src, dst);
      expect(read('A.txt'), 'upper');
      expect(read('a.txt'), 'lower');
      expect(dst.listSync(), hasLength(2));
    }, testOn: 'linux');
  });

  group('moveDirectoryMerging', () {
    test('同盘改名：不逐文件落盘', () async {
      write(src, 'a', 'a');
      int flushes = 0;
      await moveDirectoryMerging(
        src,
        dst,
        flushFile: (String _) async => flushes++,
      );
      expect(flushes, 0);
      expect(read('a'), 'a');
      expect(src.existsSync(), isFalse);
    });

    test('目标已有内容：合并，落盘之后才删源', () async {
      write(src, 'a', 'new');
      write(dst, 'b', 'keep');
      await moveDirectoryMerging(
        src,
        dst,
        flushFile: (String _) async =>
            expect(File(p.join(src.path, 'a')).existsSync(), isTrue),
      );
      expect(read('a'), 'new');
      expect(read('b'), 'keep');
      expect(src.existsSync(), isFalse);
    });
  });
}
