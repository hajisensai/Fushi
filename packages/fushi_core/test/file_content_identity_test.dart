import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 「两个文件是不是同一份」只认内容：长度相等、内容不同（SQLite 页对齐的典型情形）不算同一份。
void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi-same-content-'));
  tearDown(() => tmp.deleteSync(recursive: true));

  File write(String name, List<int> bytes) =>
      File(p.join(tmp.path, name))..writeAsBytesSync(bytes);

  test('内容相同为真；长度不同、长度相同内容不同都为假', () async {
    final File a = write('a', <int>[1, 2, 3, 4]);
    expect(
      await filesHaveSameContent(a, write('b', <int>[1, 2, 3, 4])),
      isTrue,
    );
    expect(await filesHaveSameContent(a, write('c', <int>[1, 2, 3])), isFalse);
    expect(
      await filesHaveSameContent(a, write('d', <int>[1, 2, 3, 5])),
      isFalse,
    );
    expect(
      await filesHaveSameContent(write('e', <int>[]), write('f', <int>[])),
      isTrue,
    );
  });

  test('跨块比较：差异落在最后一个不满的块里也认得出', () async {
    final List<int> base = List<int>.generate(1000, (int i) => i % 251);
    final File a = write('a', base);
    final File same = write('same', base);
    final File diff = write('diff', <int>[...base.take(999), 7]);
    expect(await filesHaveSameContent(a, same, chunkSize: 64), isTrue);
    expect(await filesHaveSameContent(a, diff, chunkSize: 64), isFalse);
  });
}
