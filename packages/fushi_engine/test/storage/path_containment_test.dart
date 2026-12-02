import 'dart:io';

import 'package:fushi_engine/storage/path_containment.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  final String root = p.join(Directory.systemTemp.path, 'fushi_pc_root');

  test('local：严格包含不含根本身，同前缀兄弟目录与 `..` 逃逸都不算', () {
    final PathContainment c = PathContainment.local(root);
    expect(c.contains(p.join(root, 'a', 'b.txt')), isTrue);
    expect(c.contains(root), isFalse);
    expect(c.containsOrIs(root), isTrue);
    expect(c.contains('${root}_extra${p.separator}x'), isFalse);
    expect(c.contains(p.join(root, '..', 'x')), isFalse);
    expect(c.contains(p.join(root, 'a', '..', 'b')), isTrue);
  });

  test('local：大小写不敏感平台上大小写差异绕不过去，段保留原大小写', () {
    final PathContainment c = PathContainment.local(root);
    final String mixed = p.join(root, 'OEBPS', 'Text', 'Ch1.xhtml');
    expect(c.segmentsOf(mixed), <String>['OEBPS', 'Text', 'Ch1.xhtml']);
    expect(c.segmentsOf(root), isEmpty);
    expect(c.segmentsOf(p.join(root, '..', 'x')), isNull);
    if (Platform.isWindows) {
      expect(c.contains(mixed.toUpperCase()), isTrue);
    }
  });

  test('lexical：按给定风格判，不碰本机文件系统', () {
    final PathContainment w = PathContainment.lexical(
      r'C:\Books',
      context: p.windows,
    );
    expect(w.segmentsOf(r'C:\Books\vol1\001.jpg'), <String>['vol1', '001.jpg']);
    expect(w.segmentsOf(r'C:\Books'), isEmpty);
    expect(w.segmentsOf(r'C:\Books2\x.jpg'), isNull);
    expect(w.segmentsOf(r'D:\Books\x.jpg'), isNull);
    final PathContainment u = PathContainment.lexical(
      '/books',
      context: p.posix,
    );
    expect(u.containsOrIs('/books/a/../b'), isTrue);
    expect(u.containsOrIs('/books/../etc'), isFalse);
  });

  test('hasParentSegment / isRootedPath', () {
    expect(hasParentSegment('a/../b'), isTrue);
    expect(hasParentSegment(r'a\..\b'), isTrue);
    expect(hasParentSegment('a/ .. /b'), isTrue);
    expect(hasParentSegment('..'), isTrue);
    expect(hasParentSegment('a..b/c'), isFalse);
    expect(hasParentSegment('a/./b'), isFalse);
    expect(isRootedPath('/a'), isTrue);
    expect(isRootedPath(r'\a'), isTrue);
    expect(isRootedPath('C:foo'), isTrue);
    expect(isRootedPath('a/b'), isFalse);
  });

  test('untrustedRelativeTarget：空 / 带根 / `..` 逃逸为 null，根内返回 normalize 路径', () {
    expect(untrustedRelativeTarget(root, ''), isNull);
    expect(untrustedRelativeTarget(root, '/etc/passwd'), isNull);
    expect(untrustedRelativeTarget(root, '../x'), isNull);
    expect(untrustedRelativeTarget(root, 'a/../../x'), isNull);
    expect(untrustedRelativeTarget(root, '..'), isNull);
    expect(
      untrustedRelativeTarget(root, 'a/./b/../c.txt'),
      p.normalize(p.join(root, 'a', 'c.txt')),
    );
    expect(untrustedRelativeTarget(root, '.'), p.normalize(root));
  });

  test('slashPathUnder：逐字节、分隔符边界、尾 `/` 一样', () {
    expect(slashPathUnder('dict', 'dict/a/b.json'), 'a/b.json');
    expect(slashPathUnder('dict/', 'dict/a'), 'a');
    expect(slashPathUnder('dict', 'dict/'), '');
    expect(slashPathUnder('dict', 'dict'), isNull);
    expect(slashPathUnder('/a/books', '/a/books_extra/x'), isNull);
    expect(slashPathUnder('/a/Books', '/a/books/x'), isNull);
    expect(slashPathUnder('/a/books', '/a/books/../x'), '../x');
  });
}
