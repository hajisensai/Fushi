import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart'
    show DuplicatePolicy;
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/library_scan/library_scan_host.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 跨宿主等价（架构重构 E1 审计「修正后的方案」）：同一份磁盘 fixture 分别用「app 形态」
/// 与「服务端形态」的宿主端口扫一遍，入库结果只在宿主能力声明的差异上不同——
/// PDF（app 有栅格化端口、服务端没有）与缺失策略（种类登记：app keep、服务端 prune）。
/// 垃圾条目（AppleDouble `._`）与下载暂存目录（`.fushi-incoming`）两边一样不入库。
void main() {
  late Directory tmp;
  late Directory books;
  late Directory videos;
  late Directory manga;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_scan_equiv_');
    books = Directory(p.join(tmp.path, 'books'))..createSync();
    videos = Directory(p.join(tmp.path, 'videos'))..createSync();
    manga = Directory(p.join(tmp.path, 'manga'))..createSync();
    _writeEpub(p.join(books.path, 'alpha.epub'), 'Alpha');
    _writeEpub(p.join(books.path, 'sub', 'beta.epub'), 'Beta');
    File(p.join(books.path, 'gamma.pdf')).writeAsStringSync('%PDF-1.4');
    File(p.join(books.path, '._alpha.epub')).writeAsStringSync('junk');
    File(p.join(videos.path, 'ep01.mkv')).writeAsStringSync('episode one');
    File(p.join(videos.path, 'ep02.mkv')).writeAsStringSync('episode two');
    File(p.join(videos.path, '._ep01.mkv')).writeAsStringSync('junk');
    File(p.join(videos.path, '.fushi-incoming', 'partial.mkv'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('half');
    // 命令行写输出被强行中断留下的草稿（BUG-6480）。
    File(
      p.join(videos.path, '.fushi-84903-bef8af5.partial.mkv'),
    ).writeAsStringSync('half');
    _writeEpub(p.join(books.path, '.fushi-1-0.partial.epub'), 'Half');
    _writeMokuro(p.join(manga.path, 'vol1'), 'Vol 1');
    _writeMokuro(p.join(manga.path, 'vol2'), 'Vol 2');
  });

  tearDown(() {
    enginePaths = const UninstalledEnginePaths();
    EpubStorage.debugBaseDirectoryOverride = null;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<_Inventory> scanAll(_TestHost host, String dataDir) async {
    final Directory docs = Directory(p.join(tmp.path, dataDir))
      ..createSync(recursive: true);
    enginePaths = FixedEnginePaths(documents: docs, support: docs, temp: docs);
    EpubStorage.debugBaseDirectoryOverride = null;
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    try {
      final SourceLibraryScanner scanner = SourceLibraryScanner(
        db,
        host: host,
        transcribeAudiobook: null,
        requestVideoContentFullHash: () {},
      );
      Future<SourceScanSummary> scan(
        SourceLibraryKind kind,
        Directory root,
      ) async {
        final int id = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: kind.dbValue,
            mediaKind: kind.dbValue,
            rootPath: root.path,
            createdAt: 1,
          ),
        );
        return scanner.scan((await db.getMediaSourceById(id))!);
      }

      final Map<SourceLibraryKind, SourceScanSummary> first =
          <SourceLibraryKind, SourceScanSummary>{
            for (final (SourceLibraryKind, Directory) e
                in <(SourceLibraryKind, Directory)>[
                  (SourceLibraryKind.book, books),
                  (SourceLibraryKind.video, videos),
                  (SourceLibraryKind.manga, manga),
                ])
              e.$1: await scan(e.$1, e.$2),
          };
      return _Inventory(
        summaries: first,
        bookTitles: <String>{
          for (final EpubBookRow b in await db.getAllEpubBooks()) b.title,
        },
        videoNames: <String>{
          for (final VideoBookRow v in await db.allVideoBooks())
            p.basename(rootRegistry.localPathOrEmpty(v.videoPath)),
        },
        pdfImports: Set<String>.of(host.pdfImports),
      );
    } finally {
      await db.close();
    }
  }

  test('app 形态与服务端形态只在 PDF 能力上不同；垃圾 / 暂存条目两边都不入库', () async {
    final _Inventory app = await scanAll(_TestHost.app(), 'app');
    final _Inventory server = await scanAll(_TestHost.server(), 'server');

    for (final _Inventory inv in <_Inventory>[app, server]) {
      for (final SourceScanSummary s in inv.summaries.values) {
        expect(s.error, isNull, reason: '${s.mediaKind}: ${s.error}');
      }
      expect(inv.videoNames, <String>{'ep01.mkv', 'ep02.mkv'});
      expect(
        inv.bookTitles,
        containsAll(<String>['Alpha', 'Beta', 'Vol 1', 'Vol 2']),
      );
    }
    // 宿主能力差异：只有 app 把 PDF 交给栅格化端口。
    expect(app.pdfImports, <String>{'gamma.pdf'});
    expect(server.pdfImports, isEmpty);
    expect(app.bookTitles, server.bookTitles);
    expect(
      app.summaries[SourceLibraryKind.book]!.discoveredPaths.map(p.basename),
      unorderedEquals(<String>['alpha.epub', 'beta.epub', 'gamma.pdf']),
    );
    expect(
      server.summaries[SourceLibraryKind.book]!.discoveredPaths.map(p.basename),
      unorderedEquals(<String>['alpha.epub', 'beta.epub']),
    );
  });
}

class _Inventory {
  _Inventory({
    required this.summaries,
    required this.bookTitles,
    required this.videoNames,
    required this.pdfImports,
  });

  final Map<SourceLibraryKind, SourceScanSummary> summaries;
  final Set<String> bookTitles;
  final Set<String> videoNames;
  final Set<String> pdfImports;
}

/// 测试宿主：能力按 app / 服务端的声明给，平台相关的部分（PDF 栅格化）用桩记下调用。
class _TestHost implements LibraryScanHost {
  _TestHost._({
    required this.host,
    required this.withPdf,
    required this.claimsUnsourcedRows,
  });

  factory _TestHost.app() => _TestHost._(
    host: LibraryHost.app,
    withPdf: true,
    claimsUnsourcedRows: false,
  );

  factory _TestHost.server() => _TestHost._(
    host: LibraryHost.server,
    withPdf: false,
    claimsUnsourcedRows: true,
  );

  @override
  final LibraryHost host;
  final bool withPdf;
  @override
  final bool claimsUnsourcedRows;
  final List<String> pdfImports = <String>[];

  static final SourceScanLocks _locks = SourceScanLocks();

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
  PdfImportPort? get pdf => withPdf ? _PdfStub(pdfImports) : null;

  @override
  PureAudioHandoffPort? get pureAudio => null;

  @override
  Future<void> Function(int collectionId, String discRootPath)?
  get applyDiscArtwork => null;

  @override
  void onVideoGrouped(List<int> collectionIds) {}

  @override
  String get preferredSubtitleLanguage => '';

  @override
  SourceMissingPrune get prune => const SourceMissingPrune();
}

class _PdfStub implements PdfImportPort {
  _PdfStub(this.calls);

  final List<String> calls;

  @override
  Future<String> importBook({
    required FushiDatabase db,
    required String filePath,
    required String fileName,
    required String title,
    required int sourceId,
    required DuplicatePolicy policy,
  }) async {
    calls.add(p.basename(filePath));
    return 'pdf:$title';
  }

  @override
  Future<({int pageCount, String? coverRel})> rebuildBookDirInPlace({
    required String filePath,
    required String extractDir,
  }) async => (pageCount: 0, coverRel: null);

  @override
  Future<String> importManga({
    required FushiDatabase db,
    required String pdfPath,
    required String fileName,
    required String title,
    required int sourceId,
    required DuplicatePolicy policy,
  }) async {
    calls.add(p.basename(pdfPath));
    return 'pdf:$title';
  }
}

void _writeEpub(String path, String title) {
  final Archive archive = Archive();
  void add(String name, String content) {
    final List<int> bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('mimetype', 'application/epub+zip');
  add(
    'META-INF/container.xml',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
        '<rootfiles><rootfile full-path="OEBPS/content.opf" '
        'media-type="application/oebps-package+xml"/></rootfiles></container>',
  );
  add(
    'OEBPS/content.opf',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>$title</dc:title></metadata>'
        '<manifest><item id="chapter" href="chapter.xhtml" media-type="application/xhtml+xml"/></manifest>'
        '<spine><itemref idref="chapter"/></spine></package>',
  );
  add(
    'OEBPS/chapter.xhtml',
    '<?xml version="1.0" encoding="UTF-8"?>'
        '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Chapter</title></head>'
        '<body><p>Hello.</p></body></html>',
  );
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive)!);
}

void _writeMokuro(String dir, String title) {
  File(p.join(dir, 'images', 'p001.jpg'))
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(<int>[1, 2, 3]);
  File(p.join(dir, '$title.mokuro')).writeAsStringSync(
    jsonEncode(<String, Object?>{
      'version': '0.2.0',
      'title': title,
      'pages': <Object?>[
        <String, Object?>{
          'img_width': 800,
          'img_height': 1200,
          'img_path': 'images/p001.jpg',
          'blocks': <Object?>[],
        },
      ],
    }),
  );
}
