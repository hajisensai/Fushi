import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' hide ZLibEncoder;
import 'package:fushi_engine/srs/apkg/srs_zip_file_reader.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:fushi_engine/utils/archive/zip_central_directory.dart';
import 'package:fushi_engine/utils/archive/zip_entry_decoder.dart';
import 'package:fushi_engine/utils/archive/zip_range_archive.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const int _actual = 32 << 20;
const int _declared = 1000;

/// 只含一个 32 MiB 全零条目的 zip，本地头与目录里都谎报成 [declared] 字节。
Uint8List _lyingZip({int declared = _declared}) {
  final Archive a = Archive()
    ..addFile(ArchiveFile('index.json', _actual, Uint8List(_actual)));
  final Uint8List zip = Uint8List.fromList(ZipEncoder().encode(a)!);
  final ByteData view = ByteData.sublistView(zip);
  final int central = view.getUint32(zip.length - 6, Endian.little);
  expect(view.getUint32(central, Endian.little), 0x02014b50);
  expect(view.getUint32(central + 24, Endian.little), _actual);
  view
    ..setUint32(22, declared, Endian.little)
    ..setUint32(central + 24, declared, Endian.little);
  return zip;
}

Future<ZipRangeArchive> _open(Uint8List zip) => ZipRangeArchive.open(
  length: zip.length,
  read: (int offset, int length) async =>
      Uint8List.sublistView(zip, offset, offset + length),
);

final Matcher _overrun = contains('expands beyond its declared 1000 bytes');

void main() {
  test('声明很小、实际很大：一越过声明大小就中止，多出来的不交出去', () {
    final Uint8List data = Uint8List.fromList(
      ZLibEncoder(raw: true).convert(Uint8List(_actual)),
    );
    int delivered = 0;
    final ZipEntryDecoder decoder = ZipEntryDecoder(
      name: 'bomb',
      method: ZipEntryDecoder.deflate,
      // 大于 zlib 一次吐出的量：看得出是中途停的，而不是第一片就拒。
      declaredSize: 1 << 20,
      onChunk: (List<int> chunk) => delivered += chunk.length,
    );
    expect(() => decoder.add(data), throwsFormatException);
    expect(delivered, greaterThan(0));
    expect(delivered, lessThanOrEqualTo(1 << 20));
  });

  test('原样存放的条目同样按声明大小核对，多了少了都拒', () {
    Uint8List decode(int declared) => ZipEntryDecoder.decode(
      name: 'x',
      method: ZipEntryDecoder.stored,
      declaredSize: declared,
      data: Uint8List.fromList(<int>[1, 2, 3]),
    );
    expect(decode(3), <int>[1, 2, 3]);
    expect(() => decode(2), throwsFormatException);
    expect(() => decode(4), throwsFormatException);
  });

  test(
    'ZipRangeArchive.readEntry：谎报大小的条目抛 ZipCentralDirectoryException',
    () async {
      final ZipRangeArchive small = await _open(_lyingZip());
      await expectLater(
        small.readEntry('index.json'),
        throwsA(
          isA<ZipCentralDirectoryException>().having(
            (ZipCentralDirectoryException e) => e.message,
            'message',
            _overrun,
          ),
        ),
      );
      // 声明得比实际大：解完核对大小不符，一样拒。
      final ZipRangeArchive big = await _open(_lyingZip(declared: _actual + 1));
      await expectLater(
        big.readEntry('index.json', maxBytes: _actual * 2),
        throwsA(isA<ZipCentralDirectoryException>()),
      );
    },
  );

  group('落盘 / 整读的其它入口', () {
    late Directory dir;
    late File zip;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('zip_entry_decoder_');
      zip = File(p.join(dir.path, 'lying.zip'))..writeAsBytesSync(_lyingZip());
    });
    tearDown(() => dir.delete(recursive: true));

    test('卡组包：整读与流式落盘都中止，盘上不超过声明大小', () async {
      final SrsZipEntry entry = srsReadZipIndex(zip.path)['index.json']!;
      final Matcher corrupt = throwsA(
        isA<SrsZipFormatException>().having(
          (SrsZipFormatException e) => e.message,
          'message',
          _overrun,
        ),
      );
      await expectLater(srsReadZipEntry(zip.path, entry), corrupt);
      final File out = File(p.join(dir.path, 'out'));
      final RandomAccessFile raf = zip.openSync();
      try {
        expect(() => srsExtractZipEntrySync(raf, entry, out), corrupt);
      } finally {
        raf.closeSync();
      }
      expect(out.lengthSync(), lessThanOrEqualTo(_declared));
    });

    test('writeZipEntryStreaming 不带上限也中止', () {
      final ArchiveFile entry = ZipDecoder()
          .decodeBytes(zip.readAsBytesSync())
          .files
          .single;
      final OutputStream out = OutputStream();
      expect(
        () => writeZipEntryStreaming(entry, out),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            _overrun,
          ),
        ),
      );
      expect(out.length, lessThanOrEqualTo(_declared));
    });
  });
}
