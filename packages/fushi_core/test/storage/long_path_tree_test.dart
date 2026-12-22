import 'dart:io';

import 'package:fushi_core/storage/long_path_tree.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;
  late File file;

  setUp(() {
    root = Directory.systemTemp.createTempSync('fushi-tree-');
    addTearDown(() => root.deleteSync(recursive: true));
    final String deep = p.joinAll(<String>[
      root.path,
      for (int i = 0; i < 5; i++) '$i${'d' * 60}',
    ]);
    Directory(deep).createSync(recursive: true);
    file = File(p.join(deep, 'a.txt'))..writeAsStringSync('x');
  });

  void check(List<FileSystemEntity> all) {
    expect(all.whereType<Directory>(), hasLength(5));
    expect(all.whereType<File>().single.path, file.path);
    expect(all.whereType<File>().single.readAsStringSync(), 'x');
  }

  test('超过 260 字符的目录树列得全，交出去的是平常路径', () async {
    check(listTreeSync(root.path));
    check(await listTree(root.path).toList());
    check(listTreeSync(root.path, followLinks: true));
  });

  test('根带 `..`、正斜杠、结尾分隔符：实体仍挂在调用方给的根下', () {
    final String parent = root.parent.path.replaceAll(r'\', '/');
    final String name = p.basename(root.path);
    for (final String given in <String>[
      '$parent/$name/../$name',
      '${root.path}${p.separator}',
    ]) {
      final List<FileSystemEntity> all = listTreeSync(given);
      expect(all, hasLength(6), reason: given);
      expect(
        all.every((FileSystemEntity e) => e.path.startsWith(given)),
        isTrue,
        reason: given,
      );
      expect(all.whereType<File>().single.readAsStringSync(), 'x');
    }
  });

  test('相对根：按当前目录解析，交出去的仍是相对路径', () {
    final List<String> paths = <String>[
      for (final FileSystemEntity e in listTreeSync('lib/storage'))
        p.normalize(e.path),
    ];
    expect(paths, contains(p.join('lib', 'storage', 'long_path_tree.dart')));
  });

  test('根不存在：照旧抛 FileSystemException / 流里报错', () async {
    final String missing = p.join(root.path, 'none');
    expect(() => listTreeSync(missing), throwsA(isA<FileSystemException>()));
    await expectLater(
      listTree(missing).toList(),
      throwsA(isA<FileSystemException>()),
    );
  });
}
