import 'dart:io';

import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('超过 260 字符的目录树列得全，交出去的是平常路径', () {
    final Directory root = Directory.systemTemp.createTempSync('fushi-tree-');
    addTearDown(() => root.deleteSync(recursive: true));
    final String deep = p.joinAll(<String>[
      root.path,
      for (int i = 0; i < 5; i++) '$i${'d' * 60}',
    ]);
    Directory(deep).createSync(recursive: true);
    final File file = File(p.join(deep, 'a.txt'))..writeAsStringSync('x');

    final List<FileSystemEntity> all = listTreeSync(root.path).toList();
    expect(all.whereType<Directory>(), hasLength(5));
    expect(all.whereType<File>().single.path, file.path);
    expect(all.whereType<File>().single.readAsStringSync(), 'x');
  });
}
