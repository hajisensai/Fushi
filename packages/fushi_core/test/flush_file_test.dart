import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('fushi_flush_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  File write(String name) =>
      File(p.join(tmp.path, name))..writeAsStringSync(name);

  test('copyFileToDisk：副本完整，原件不动', () async {
    final File source = write('a');
    final File copied = await copyFileToDisk(source, p.join(tmp.path, 'b'));
    expect(copied.readAsStringSync(), 'a');
    expect(source.existsSync(), isTrue);
  });

  test('只读文件也能刷，刷完仍是只读', () async {
    final File file = write('ro');
    if (Platform.isWindows) {
      Process.runSync('attrib', <String>['+R', file.path]);
    } else {
      Process.runSync('chmod', <String>['444', file.path]);
    }
    final String before = file.statSync().modeString();
    final DateTime modified = file.lastModifiedSync();
    flushFileToDiskSync(file.path);
    await flushFileToDisk(file.path);
    expect(file.statSync().modeString(), before);
    expect(file.lastModifiedSync(), modified);
    if (Platform.isWindows) {
      expect(
        () => file.writeAsStringSync('x'),
        throwsA(isA<FileSystemException>()),
      );
      Process.runSync('attrib', <String>['-R', file.path]);
    }
  });

  test('文件不在时抛错，不冒充已落盘', () async {
    final String missing = p.join(tmp.path, 'gone', 'x');
    await expectLater(
      flushFileToDisk(missing),
      throwsA(isA<FileSystemException>()),
    );
    expect(
      () => flushFileToDiskSync(missing),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('FileFlushBatch：按个数和字节数分批，drain 之后一个不漏', () async {
    final List<String> flushed = <String>[];
    final FileFlushBatch batch = FileFlushBatch(
      flush: (String path) async => flushed.add(path),
      maxFiles: 3,
      maxBytes: 100,
    );
    await batch.add('1', 1);
    await batch.add('2', 1);
    expect(flushed, isEmpty);
    await batch.add('3', 1);
    expect(flushed, <String>['1', '2', '3']);
    await batch.add('4', 100);
    expect(flushed.last, '4');
    await batch.add('5', 1);
    await batch.drain();
    expect(flushed, <String>['1', '2', '3', '4', '5']);
  });

  test('FileFlushBatch：onFlushed 在一批落盘之后拿到这一批，有失败就不调', () async {
    final List<String> flushed = <String>[];
    final List<List<String>> landed = <List<String>>[];
    final FileFlushBatch batch = FileFlushBatch(
      flush: (String path) async {
        if (path == 'bad') throw const FileSystemException('EIO');
        flushed.add(path);
      },
      onFlushed: (List<String> paths) async {
        expect(flushed, containsAll(paths));
        landed.add(paths);
      },
      maxFiles: 2,
    );
    await batch.add('1', 1);
    await batch.add('2', 1);
    await batch.add('3', 1);
    await batch.drain();
    await batch.drain();
    expect(landed, <List<String>>[
      <String>['1', '2'],
      <String>['3'],
    ]);
    await batch.add('4', 1);
    await expectLater(batch.add('bad', 1), throwsA(isA<FileSystemException>()));
    expect(landed, hasLength(2));
  });

  test('FileFlushBatch：一个失败也等全批结束再抛', () async {
    int finished = 0;
    final FileFlushBatch batch = FileFlushBatch(
      flush: (String path) async {
        if (path == 'bad') throw const FileSystemException('EIO');
        await Future<void>.delayed(const Duration(milliseconds: 20));
        finished++;
      },
    );
    await batch.add('bad', 1);
    await batch.add('a', 1);
    await batch.add('b', 1);
    await expectLater(batch.drain(), throwsA(isA<FileSystemException>()));
    expect(finished, 2);
  });

  test('syncDirectoriesToDisk：真目录能刷，不存在的目录不抛', () async {
    await syncDirectoriesToDisk(<String>[tmp.path, p.join(tmp.path, 'gone')]);
    await syncDirectoriesToDisk(const <String>[]);
    syncDirectoriesToDiskSync(<String>[tmp.path, p.join(tmp.path, 'gone')]);
  });
}
