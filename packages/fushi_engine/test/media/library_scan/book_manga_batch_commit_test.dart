// #5558 第二步 ④：书籍与漫画首次扫描分批写库、单批原子回滚（不留半截数据）
// 与重扫断点续扫自动化测试。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/library_scan/library_scan_host.dart';
import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart';
import 'package:fushi_engine/media/source_library/source_entry_store.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final Uint8List _kMinimalPng = _buildMinimalPng(16, 24);

Uint8List _buildMinimalPng(int width, int height) {
  final BytesBuilder raw = BytesBuilder(copy: false);
  final Uint8List row = Uint8List(1 + width * 3);
  for (int y = 0; y < height; y++) {
    raw.add(row);
  }
  final List<int> compressed = ZLibCodec().encode(raw.takeBytes());
  void chunk(BytesBuilder out, String type, List<int> data) {
    final ByteData len = ByteData(4)..setUint32(0, data.length);
    out.add(len.buffer.asUint8List());
    final List<int> t = ascii.encode(type);
    out.add(t);
    out.add(data);
    final ByteData crc = ByteData(4)
      ..setUint32(0, _crc32(<int>[...t, ...data]));
    out.add(crc.buffer.asUint8List());
  }

  final BytesBuilder out = BytesBuilder(copy: false)
    ..add(const <int>[137, 80, 78, 71, 13, 10, 26, 10]);
  final ByteData ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8)
    ..setUint8(9, 2);
  chunk(out, 'IHDR', ihdr.buffer.asUint8List());
  chunk(out, 'IDAT', compressed);
  chunk(out, 'IEND', const <int>[]);
  return out.takeBytes();
}

final List<int> _kCrcTable = List<int>.generate(256, (int n) {
  int c = n;
  for (int k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
  }
  return c;
});

int _crc32(List<int> bytes) {
  int crc = 0xffffffff;
  for (final int b in bytes) {
    crc = _kCrcTable[(crc ^ b) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

Uint8List _buildStoreZip(Map<String, Uint8List> files) {
  final BytesBuilder body = BytesBuilder(copy: false);
  final BytesBuilder central = BytesBuilder(copy: false);
  int offset = 0;
  int count = 0;
  for (final MapEntry<String, Uint8List> e in files.entries) {
    final Uint8List name = utf8.encode(e.key);
    final Uint8List data = e.value;
    final int crc = _crc32(data);
    final ByteData local = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 0x0800, Endian.little)
      ..setUint32(14, crc, Endian.little)
      ..setUint32(18, data.length, Endian.little)
      ..setUint32(22, data.length, Endian.little)
      ..setUint16(26, name.length, Endian.little);
    body
      ..add(local.buffer.asUint8List())
      ..add(name)
      ..add(data);
    final ByteData cd = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(8, 0x0800, Endian.little)
      ..setUint32(16, crc, Endian.little)
      ..setUint32(20, data.length, Endian.little)
      ..setUint32(24, data.length, Endian.little)
      ..setUint16(28, name.length, Endian.little)
      ..setUint32(42, offset, Endian.little);
    central
      ..add(cd.buffer.asUint8List())
      ..add(name);
    offset += 30 + name.length + data.length;
    count++;
  }
  final Uint8List cdBytes = central.takeBytes();
  final ByteData eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, count, Endian.little)
    ..setUint16(10, count, Endian.little)
    ..setUint32(12, cdBytes.length, Endian.little)
    ..setUint32(16, offset, Endian.little);
  return (BytesBuilder(copy: false)
        ..add(body.takeBytes())
        ..add(cdBytes)
        ..add(eocd.buffer.asUint8List()))
      .takeBytes();
}

const String _kContainerXml =
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<container version="1.0" '
    'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
    '<rootfiles><rootfile full-path="OEBPS/content.opf" '
    'media-type="application/oebps-package+xml"/></rootfiles></container>';

void _writeEpub(String path, {required String title}) {
  final String opf =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
      'unique-identifier="book-id">'
      '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
      '<dc:title>$title</dc:title><dc:language>ja</dc:language>'
      '</metadata>'
      '<manifest><item id="c1" href="chapter.xhtml" '
      'media-type="application/xhtml+xml"/></manifest>'
      '<spine><itemref idref="c1"/></spine></package>';
  const String xhtml =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>C</title></head>'
      '<body><p>本文テスト。</p></body></html>';
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(
      _buildStoreZip(<String, Uint8List>{
        'META-INF/container.xml': utf8.encode(_kContainerXml),
        'OEBPS/content.opf': utf8.encode(opf),
        'OEBPS/chapter.xhtml': utf8.encode(xhtml),
      }),
    );
}

void _writeMangaVolume(String dirPath, {int pages = 2}) {
  final Directory dir = Directory(dirPath)..createSync(recursive: true);
  for (int i = 1; i <= pages; i++) {
    File(
      p.join(dir.path, '${i.toString().padLeft(3, '0')}.png'),
    ).writeAsBytesSync(_kMinimalPng);
  }
}

class _CommitCounter extends QueryInterceptor {
  int commits = 0;

  @override
  TransactionExecutor beginTransaction(QueryExecutor parent) {
    if (parent is! TransactionExecutor) commits++;
    return super.beginTransaction(parent);
  }
}

class _LocalHost implements LibraryScanHost {
  static final SourceScanLocks _locks = SourceScanLocks();

  @override
  LibraryHost get host => LibraryHost.app;
  @override
  bool get claimsUnsourcedRows => false;
  @override
  SourceScanActivityPort get activity => _locks;
  @override
  SourceTransportPort get transport => const LocalOnlySourceTransport();
  @override
  Future<void> beforeScan() async {}
  @override
  Future<String?> ensureSourceAccess(SourceLibraryRow source) async => null;
  @override
  String blockedMessage(SourceScanBlock block) => block.wireValue;
  @override
  DelegatedSourceScan? delegatedScanner(SourceLibraryKind kind) => null;
  @override
  PdfImportPort? get pdf => null;
  @override
  PureAudioHandoffPort? get pureAudio => null;
  @override
  Future<void> Function(int, String)? get applyDiscArtwork => null;
  @override
  void onVideoGrouped(List<int> collectionIds) {}
  @override
  String get preferredSubtitleLanguage => 'ja';
  @override
  SourceMissingPrune get prune => const SourceMissingPrune(enabled: false);
}

void main() {
  late Directory tmp;
  late Directory docsDir;
  late FushiDatabase db;
  late _CommitCounter commitCounter;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('book_manga_batch_test_');
    docsDir = Directory(p.join(tmp.path, 'docs'))..createSync(recursive: true);
    enginePaths = FixedEnginePaths(
      documents: docsDir,
      support: docsDir,
      temp: docsDir,
    );
    EpubStorage.debugBaseDirectoryOverride = null;
    commitCounter = _CommitCounter();
    final QueryExecutor exec = NativeDatabase.memory();
    db = FushiDatabase.forTesting(exec.interceptWith(commitCounter));
  });

  tearDown(() async {
    await db.close();
    enginePaths = const UninstalledEnginePaths();
    EpubStorage.debugBaseDirectoryOverride = null;
    if (tmp.existsSync()) {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  Future<List<String>> bookRootDirNames() async {
    final Directory root = Directory(await EpubStorage.baseDirectory());
    if (!root.existsSync()) return const <String>[];
    return root
        .listSync(followLinks: false)
        .map((FileSystemEntity e) => p.basename(e.path))
        .toList()
      ..sort();
  }

  test(
    'books: batch commit rolls back failed batch cleanly with zero residue and resumes on rescan',
    () async {
      final Directory srcDir = Directory(p.join(tmp.path, 'books'))
        ..createSync(recursive: true);
      for (int i = 1; i <= 5; i++) {
        _writeEpub(
          p.join(srcDir.path, 'book_0$i.epub'),
          title: 'Batch Novel 0$i',
        );
      }
      final int sourceId = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Books',
          mediaKind: SourceLibraryKind.book.dbValue,
          transport: const Value('local'),
          rootPath: srcDir.path,
          createdAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;

      // 第 1 批（2 本）提交成功，第 2 批（batchIndex == 1）在事务提交前抛错。
      final SourceLibraryScanner failingScanner = SourceLibraryScanner(
        db,
        host: _LocalHost(),
        transcribeAudiobook: null,
        requestVideoContentFullHash: () {},
        bookCommitBatchSize: 2,
        onBeforeBookBatchCommit: (int batchIndex) async {
          if (batchIndex == 1) {
            throw const FileSystemException(
              'simulated disk failure on batch 2',
            );
          }
        },
      );

      final SourceScanSummary failedSummary = await failingScanner.scan(source);
      expect(failedSummary.error, contains('simulated disk failure'));
      final SourceLibraryRow afterFailSource = (await db.getMediaSourceById(
        sourceId,
      ))!;
      expect(afterFailSource.lastScanError, contains('simulated disk failure'));

      // 断言第 1 批 2 本已完整落库且有 source_entries，第 2 批无半截 DB 行与目录残留。
      final List<EpubBookMeta> afterFailBooks = await db.getEpubBookMetas();
      expect(
        afterFailBooks.map((EpubBookMeta b) => b.title).toList()..sort(),
        <String>['Batch Novel 01', 'Batch Novel 02'],
      );
      final Map<String, int> firstBatchImportedAt = <String, int>{
        for (final EpubBookMeta b in afterFailBooks) b.bookKey: b.importedAt,
      };
      final List<SourceEntryRow> entriesAfterFail = await SourceEntryStore(
        db,
      ).entriesOf(sourceId);
      expect(entriesAfterFail, hasLength(2));

      final List<String> dirsAfterFail = await bookRootDirNames();
      expect(
        dirsAfterFail.where((String n) => n.startsWith('.tmp-')),
        isEmpty,
        reason: '失败批次不得留下 .tmp-* 暂存目录',
      );
      expect(
        dirsAfterFail,
        hasLength(2),
        reason: '磁盘书库根只应有已提交第 1 批的 2 个目录，无第 2 批半截落位目录',
      );

      // 修复故障后重扫：第 1 批跳过不重导，剩余 3 本续扫入库。
      final SourceLibraryScanner resumeScanner = SourceLibraryScanner(
        db,
        host: _LocalHost(),
        transcribeAudiobook: null,
        requestVideoContentFullHash: () {},
        bookCommitBatchSize: 2,
      );
      final SourceScanSummary resumed = await resumeScanner.scan(source);
      expect(resumed.error, isNull);
      expect(resumed.importedMediaCount, 3);

      final List<EpubBookMeta> finalBooks = await db.getEpubBookMetas();
      expect(finalBooks, hasLength(5));
      for (final MapEntry<String, int> e in firstBatchImportedAt.entries) {
        final EpubBookMeta kept = finalBooks.singleWhere(
          (EpubBookMeta b) => b.bookKey == e.key,
        );
        expect(kept.importedAt, e.value, reason: '已写入的第 1 批续扫时应被索引跳过、原行不变');
      }
      expect(
        (await bookRootDirNames()).where((String n) => n.startsWith('.tmp-')),
        isEmpty,
      );
    },
  );

  test(
    'books: same-batch duplicate is skipped and corrupt epub is isolated without breaking batch',
    () async {
      final Directory srcDir = Directory(p.join(tmp.path, 'books_mixed'))
        ..createSync(recursive: true);
      _writeEpub(p.join(srcDir.path, 'a_first.epub'), title: 'Same Title');
      _writeEpub(p.join(srcDir.path, 'b_dup.epub'), title: 'Same Title');
      File(
        p.join(srcDir.path, 'c_corrupt.epub'),
      ).writeAsBytesSync(const <int>[1, 2, 3, 4]);
      _writeEpub(p.join(srcDir.path, 'd_good.epub'), title: 'Good Book');

      final int sourceId = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Mixed',
          mediaKind: SourceLibraryKind.book.dbValue,
          transport: const Value('local'),
          rootPath: srcDir.path,
          createdAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;

      final SourceLibraryScanner scanner = SourceLibraryScanner(
        db,
        host: _LocalHost(),
        transcribeAudiobook: null,
        requestVideoContentFullHash: () {},
        bookCommitBatchSize: 10,
      );
      final SourceScanSummary summary = await scanner.scan(source);
      expect(summary.importedMediaCount, 2);
      expect(summary.error, isNotNull);

      final List<EpubBookMeta> books = await db.getEpubBookMetas();
      expect(books.map((EpubBookMeta b) => b.title).toList()..sort(), <String>[
        'Good Book',
        'Same Title',
      ]);
      expect(
        (await bookRootDirNames()).where((String n) => n.startsWith('.tmp-')),
        isEmpty,
      );
    },
  );

  test(
    'manga: batch commit rolls back failed batch cleanly with zero residue and resumes on rescan',
    () async {
      final Directory srcDir = Directory(p.join(tmp.path, 'manga'))
        ..createSync(recursive: true);
      for (int i = 1; i <= 5; i++) {
        _writeMangaVolume(p.join(srcDir.path, 'SeriesA', 'Vol0$i'));
      }
      final int sourceId = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Manga',
          mediaKind: SourceLibraryKind.manga.dbValue,
          transport: const Value('local'),
          rootPath: srcDir.path,
          createdAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;

      final SourceLibraryScanner failingScanner = SourceLibraryScanner(
        db,
        host: _LocalHost(),
        transcribeAudiobook: null,
        requestVideoContentFullHash: () {},
        mangaCommitBatchSize: 2,
        onBeforeMangaBatchCommit: (int batchIndex) async {
          if (batchIndex == 1) {
            throw const FileSystemException('simulated manga batch 2 failure');
          }
        },
      );

      final SourceScanSummary failed = await failingScanner.scan(source);
      expect(failed.error, contains('simulated manga batch 2 failure'));
      final SourceLibraryRow afterFailSource = (await db.getMediaSourceById(
        sourceId,
      ))!;
      expect(
        afterFailSource.lastScanError,
        contains('simulated manga batch 2 failure'),
      );

      final List<EpubBookMeta> afterFail = await db.getEpubBookMetas();
      expect(afterFail, hasLength(2));
      final Map<String, int> firstBatchImportedAt = <String, int>{
        for (final EpubBookMeta b in afterFail) b.bookKey: b.importedAt,
      };
      final List<String> dirsAfterFail = await bookRootDirNames();
      expect(dirsAfterFail.where((String n) => n.startsWith('.tmp-')), isEmpty);
      expect(dirsAfterFail, hasLength(2));

      // 修复故障后重扫：前 2 卷跳过，后 3 卷续扫完成。
      final SourceLibraryScanner resumeScanner = SourceLibraryScanner(
        db,
        host: _LocalHost(),
        transcribeAudiobook: null,
        requestVideoContentFullHash: () {},
        mangaCommitBatchSize: 2,
      );
      final SourceScanSummary resumed = await resumeScanner.scan(source);
      expect(resumed.error, isNull);
      expect(resumed.importedMediaCount, 3);

      final List<EpubBookMeta> finalVolumes = await db.getEpubBookMetas();
      expect(finalVolumes, hasLength(5));
      for (final MapEntry<String, int> e in firstBatchImportedAt.entries) {
        final EpubBookMeta kept = finalVolumes.singleWhere(
          (EpubBookMeta b) => b.bookKey == e.key,
        );
        expect(kept.importedAt, e.value);
      }
      expect(
        (await bookRootDirNames()).where((String n) => n.startsWith('.tmp-')),
        isEmpty,
      );
    },
  );

  test(
    'batching reduces SQLite transaction commits significantly vs batch size 1',
    () async {
      final Directory srcDir = Directory(p.join(tmp.path, 'books_commits'))
        ..createSync(recursive: true);
      for (int i = 1; i <= 12; i++) {
        _writeEpub(
          p.join(srcDir.path, 'b_${i.toString().padLeft(2, '0')}.epub'),
          title: 'Commit Book ${i.toString().padLeft(2, '0')}',
        );
      }
      final int sourceId = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Commits',
          mediaKind: SourceLibraryKind.book.dbValue,
          transport: const Value('local'),
          rootPath: srcDir.path,
          createdAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;

      commitCounter.commits = 0;
      final SourceLibraryScanner scanner = SourceLibraryScanner(
        db,
        host: _LocalHost(),
        transcribeAudiobook: null,
        requestVideoContentFullHash: () {},
        bookCommitBatchSize: 6,
      );
      final SourceScanSummary summary = await scanner.scan(source);
      expect(summary.error, isNull);
      expect(summary.importedMediaCount, 12);
      // 12 本书按 6 本/批只需 2 次批提交 + 扫描收尾元数据提交，远少于逐本的 12+ 次。
      expect(commitCounter.commits, lessThanOrEqualTo(6));
    },
  );
}
