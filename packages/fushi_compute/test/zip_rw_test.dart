import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('ffc_zip_rw_test_'));
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('内存 ZIP 读写往返：AUTO 自动区分文本压缩与已压缩媒体、支持目录与空文件', () {
    final FfcZipWriter writer = FfcZipWriter.createInMemory();
    final Uint8List zipBytes;
    try {
      writer.addDirectory('assets/', unixMode: 0x1ED, mtimeSecs: 1700000000);
      writer.addBytes(
        'assets/readme.txt',
        utf8.encode('hello world ' * 100),
        compression: FfcZipCompression.auto,
        level: 6,
        unixMode: 0x1A4,
        mtimeSecs: 1700000000,
      );
      writer.addBytes(
        'assets/cover.jpg',
        Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]),
        compression: FfcZipCompression.auto,
      );
      writer.addBytes(
        'empty.bin',
        Uint8List(0),
        compression: FfcZipCompression.auto,
      );
      zipBytes = writer.finishBytes();
    } finally {
      writer.close();
    }

    final FfcZipReader reader = FfcZipReader.openBytes(zipBytes);
    try {
      final List<FfcZipEntry> entries = reader.entries;
      expect(entries.map((FfcZipEntry e) => e.name).toList(), <String>[
        'assets/',
        'assets/readme.txt',
        'assets/cover.jpg',
        'empty.bin',
      ]);
      expect(entries[0].isDirectory, isTrue);
      expect(entries[0].isFile, isFalse);

      expect(entries[1].isFile, isTrue);
      expect(entries[1].compressionMethod, 8); // Deflated
      expect(entries[1].compressedSize, lessThan(entries[1].uncompressedSize));

      expect(entries[2].isFile, isTrue);
      expect(entries[2].compressionMethod, 0); // Stored (.jpg)

      expect(entries[3].isFile, isTrue);
      expect(entries[3].compressionMethod, 0); // Stored (empty)

      final FfcZipEntry readme = reader.findFile('assets/readme.txt')!;
      expect(utf8.decode(reader.readEntry(readme.index)), 'hello world ' * 100);
      expect(
        reader.readEntry(entries[2].index),
        Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]),
      );
      expect(reader.readEntry(entries[3].index), isEmpty);
      expect(reader.findFile('missing.txt'), isNull);
    } finally {
      reader.close();
    }
  });

  test('磁盘流式写与流式单条目解压：支持进度、上限封顶与取消', () {
    final File src = File(p.join(tmp.path, 'large.txt'));
    final Uint8List payload = Uint8List.fromList(
      List<int>.generate(600 * 1024, (int i) => 65 + (i % 26)),
    );
    src.writeAsBytesSync(payload);

    final String zipPath = p.join(tmp.path, 'bundle.zip');
    final FfcArchiveProgress writeProgress = FfcArchiveProgress.create();
    final FfcZipWriter writer = FfcZipWriter.createFile(zipPath);
    try {
      final int wrote = writer.addFile(
        'dir/large.txt',
        src.path,
        compression: FfcZipCompression.deflate,
        level: 1,
        progress: writeProgress,
      );
      expect(wrote, payload.length);
      expect(writeProgress.files, 1);
      expect(writeProgress.bytes, payload.length);
      writer.finish();
    } finally {
      writer.close();
      writeProgress.dispose();
    }

    final FfcZipReader reader = FfcZipReader.openFile(zipPath);
    final FfcArchiveProgress readProgress = FfcArchiveProgress.create();
    final FfcCancelFlag cancelled = FfcCancelFlag.create()..cancel();
    try {
      final FfcZipEntry entry = reader.findFile('dir/large.txt')!;
      expect(entry.uncompressedSize, payload.length);
      expect(entry.crc32, ffcCrc32(payload));

      // maxBytes 封顶：拒绝超限条目
      expect(
        () => reader.readEntry(entry.index, maxBytes: 1024),
        throwsA(
          isA<FfcArchiveException>().having(
            (FfcArchiveException e) => e.failure,
            'failure',
            FfcArchiveFailure.tooLarge,
          ),
        ),
      );

      // 已取消标志：拒绝写出且不留半成品
      final String cancelledOut = p.join(tmp.path, 'cancelled.txt');
      expect(
        () => reader.extractEntry(entry.index, cancelledOut, cancel: cancelled),
        throwsA(isA<NativeCallCancelled>()),
      );
      expect(File(cancelledOut).existsSync(), isFalse);

      // 正常流式解出 + 进度统计
      final String extractedPath = p.join(tmp.path, 'out', 'large.txt');
      final int extracted = reader.extractEntry(
        entry.index,
        extractedPath,
        progress: readProgress,
      );
      expect(extracted, payload.length);
      expect(readProgress.files, 1);
      expect(readProgress.bytes, payload.length);
      expect(File(extractedPath).readAsBytesSync(), payload);
    } finally {
      reader.close();
      readProgress.dispose();
      cancelled.dispose();
    }
  });

  test('没有封口就 close 的磁盘写入器不留下文件（取消 / 中途失败）', () {
    final File src = File(p.join(tmp.path, 'src.txt'))
      ..writeAsStringSync('payload');
    final String zipPath = p.join(tmp.path, 'cancelled.zip');
    final FfcCancelFlag cancelled = FfcCancelFlag.create()..cancel();
    final FfcZipWriter writer = FfcZipWriter.createFile(zipPath);
    try {
      writer.addBytes('done.txt', utf8.encode('done'));
      expect(
        () => writer.addFile('src.txt', src.path, cancel: cancelled),
        throwsA(isA<NativeCallCancelled>()),
      );
    } finally {
      writer.close();
      cancelled.dispose();
    }
    expect(File(zipPath).existsSync(), isFalse);
  });

  test('损坏 CRC 的 ZIP 条目会被拒绝，且流式解压不留半成品文件', () {
    final FfcZipWriter writer = FfcZipWriter.createInMemory();
    final Uint8List zipBytes;
    try {
      writer.addBytes(
        'data.txt',
        utf8.encode('checksum payload verify'),
        compression: FfcZipCompression.stored,
      );
      zipBytes = writer.finishBytes();
    } finally {
      writer.close();
    }
    final Uint8List corrupted = Uint8List.fromList(zipBytes);
    final int idx = String.fromCharCodes(corrupted).indexOf('checksum');
    expect(idx, greaterThan(0));
    corrupted[idx] ^= 0xFF;

    final FfcZipReader reader = FfcZipReader.openBytes(corrupted);
    try {
      expect(
        () => reader.readEntry(0),
        throwsA(
          isA<FfcArchiveException>().having(
            (FfcArchiveException e) => e.failure,
            'failure',
            FfcArchiveFailure.corrupt,
          ),
        ),
      );
      final String dest = p.join(tmp.path, 'corrupt.txt');
      expect(
        () => reader.extractEntry(0, dest),
        throwsA(
          isA<FfcArchiveException>().having(
            (FfcArchiveException e) => e.failure,
            'failure',
            FfcArchiveFailure.corrupt,
          ),
        ),
      );
      expect(File(dest).existsSync(), isFalse);
    } finally {
      reader.close();
    }
  });

  test('非 ZIP 坏数据打开时报 FfcArchiveFailure.corrupt', () {
    expect(
      () =>
          FfcZipReader.openBytes(Uint8List.fromList(utf8.encode('not a zip'))),
      throwsA(
        isA<FfcArchiveException>().having(
          (FfcArchiveException e) => e.failure,
          'failure',
          FfcArchiveFailure.corrupt,
        ),
      ),
    );
  });
}
