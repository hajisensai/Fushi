// #5558 归组不变性基线测试：用同一套视频 / 书籍 / 漫画样本锁住首次扫描、
// 无变化重扫、少量增量重扫以及本地 vs 网络（WebDAV）传输的归组结果，确保后续
// 扫描或归组优化不会改变合集划分、成员集合与卷序。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/library_scan/library_scan_host.dart';
import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final Uint8List _kMinimalPng = _buildMinimalPng(20, 40);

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

void _writeEpub(
  String path, {
  required String title,
  String? seriesName,
  int? seriesIndex,
}) {
  final String seriesMeta = seriesName == null
      ? ''
      : '<meta property="belongs-to-collection" id="c1">$seriesName</meta>'
            '<meta refines="#c1" property="collection-type">series</meta>'
            '${seriesIndex == null ? '' : '<meta refines="#c1" property="group-position">$seriesIndex</meta>'}';
  final String opf =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
      'unique-identifier="book-id">'
      '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
      '<dc:title>$title</dc:title><dc:language>ja</dc:language>$seriesMeta'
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

class _MirrorWebDavFs implements SourceFileSystem, SourceByteReader {
  _MirrorWebDavFs({required this.localRoot, required this.remoteRoot});

  final String localRoot;
  final String remoteRoot;

  @override
  bool get isLocal => false;

  String _toRemote(String localPath) {
    final String rel = p.relative(localPath, from: localRoot);
    return p.url.joinAll(<String>[remoteRoot, ...p.split(rel)]);
  }

  String _toLocal(String remotePath) {
    final String rel = p.url.relative(remotePath, from: remoteRoot);
    return p.joinAll(<String>[localRoot, ...p.url.split(rel)]);
  }

  @override
  Future<List<SourceFileEntry>> listFiles(
    String dirPath, {
    bool recursive = false,
  }) async {
    final List<SourceFileEntry> out = <SourceFileEntry>[];
    List<String> level = <String>[_toLocal(dirPath)];
    while (level.isNotEmpty) {
      final List<String> next = <String>[];
      for (final String current in level) {
        await for (final FileSystemEntity e in Directory(
          current,
        ).list(followLinks: false)) {
          if (e is File) {
            final FileStat stat = e.statSync();
            final int mtime = stat.modified.toUtc().millisecondsSinceEpoch;
            out.add(
              SourceFileEntry(
                name: p.basename(e.path),
                path: _toRemote(e.path),
                isDirectory: false,
                sizeBytes: stat.size,
                modifiedAt: mtime,
                etag: '"${stat.size}-$mtime"',
              ),
            );
          } else if (e is Directory) {
            if (recursive) {
              next.add(e.path);
            } else {
              out.add(
                SourceFileEntry(
                  name: p.basename(e.path),
                  path: _toRemote(e.path),
                  isDirectory: true,
                ),
              );
            }
          }
        }
      }
      level = next;
    }
    out.sort(
      (SourceFileEntry a, SourceFileEntry b) => a.path.compareTo(b.path),
    );
    return out;
  }

  @override
  Future<List<String>> listSiblingNames(String filePath) async {
    final Directory dir = File(_toLocal(filePath)).parent;
    if (!await dir.exists()) return const <String>[];
    return <String>[
      await for (final FileSystemEntity e in dir.list(followLinks: false))
        if (e is File) p.basename(e.path),
    ];
  }

  @override
  Future<String> readText(String filePath) =>
      File(_toLocal(filePath)).readAsString();

  @override
  Future<String> copyToLocal(String filePath, String destDir) async {
    final String dst = p.join(destDir, p.url.basename(filePath));
    await File(_toLocal(filePath)).copy(dst);
    return dst;
  }

  @override
  Future<Uint8List> readRange(String filePath, int offset, int length) async {
    final RandomAccessFile raf = await File(_toLocal(filePath)).open();
    try {
      final int total = await raf.length();
      if (offset >= total || length <= 0) return Uint8List(0);
      await raf.setPosition(offset);
      final int n = (total - offset) < length ? (total - offset) : length;
      return await raf.read(n);
    } finally {
      await raf.close();
    }
  }

  @override
  Future<Uint8List> readBytes(String filePath) =>
      File(_toLocal(filePath)).readAsBytes();
}

class _DualTransportPort implements SourceTransportPort {
  _DualTransportPort(this.mounts);

  final Map<String, String> mounts;

  @override
  Future<OpenedSourceFileSystem> open(
    SourceLibraryRow source, {
    required bool streamNamespace,
    void Function(String dirPath, Object error)? onUnreadableDirectory,
    SourceListingProgressCallback? onDirectoryListed,
  }) async {
    if (source.transport == 'local') {
      return const LocalOnlySourceTransport().open(
        source,
        streamNamespace: streamNamespace,
        onUnreadableDirectory: onUnreadableDirectory,
        onDirectoryListed: onDirectoryListed,
      );
    }
    return (
      files: _MirrorWebDavFs(
        localRoot: mounts[source.rootPath]!,
        remoteRoot: source.rootPath,
      ),
      scanRoot: source.rootPath,
      close: () async {},
    );
  }

  @override
  OpenedSourceFileSystem adopt(
    SourceLibraryRow source,
    SourceFileSystem fs, {
    required bool streamNamespace,
  }) => (files: fs, scanRoot: source.rootPath, close: () async {});
}

class _TestHost implements LibraryScanHost {
  _TestHost(Map<String, String> mounts)
    : _transport = _DualTransportPort(mounts);

  static final SourceScanLocks _locks = SourceScanLocks();
  final _DualTransportPort _transport;

  @override
  LibraryHost get host => LibraryHost.app;
  @override
  bool get claimsUnsourcedRows => false;
  @override
  SourceScanActivityPort get activity => _locks;
  @override
  SourceTransportPort get transport => _transport;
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

/// 一次「首扫 → 无变化重扫 → 增量重扫」的归组快照。
typedef _GroupingRun = ({
  Map<String, List<String>> first,
  Map<String, List<String>> incremental,
});

/// 抽取库内「合集名 → 有序成员标题列表」，抹平自增 ID 与路径差异用于跨传输 / 跨重扫对照。
Future<Map<String, List<String>>> _collectionSnapshot(FushiDatabase db) async {
  final List<MediaCollectionRow> collections = await db
      .getAllMediaCollections();
  final List<MediaCollectionItemRow> items = await db.getAllCollectionItems();
  final Map<String, String> videoTitles = <String, String>{
    for (final VideoBookRow v in await db.allVideoBooks()) v.bookUid: v.title,
  };
  final Map<String, String> bookTitles = <String, String>{
    for (final EpubBookRow b in await db.getAllEpubBooks()) ...<String, String>{
      b.bookKey: b.title,
      if (b.uid.isNotEmpty) b.uid: b.title,
    },
  };
  final Map<int, List<MediaCollectionItemRow>> byCol =
      <int, List<MediaCollectionItemRow>>{};
  for (final MediaCollectionItemRow item in items) {
    (byCol[item.collectionId] ??= <MediaCollectionItemRow>[]).add(item);
  }
  final Map<String, List<String>> snapshot = <String, List<String>>{};
  for (final MediaCollectionRow c in collections) {
    final List<MediaCollectionItemRow> rows =
        List<MediaCollectionItemRow>.of(
          byCol[c.id] ?? const <MediaCollectionItemRow>[],
        )..sort(
          (MediaCollectionItemRow a, MediaCollectionItemRow b) =>
              a.sortIndex.compareTo(b.sortIndex),
        );
    snapshot[c.name] = <String>[
      for (final MediaCollectionItemRow r in rows)
        r.mediaType == 'video'
            ? (videoTitles[r.entryKey] ?? r.entryKey)
            : (bookTitles[r.entryKey] ?? r.entryKey),
    ];
  }
  return snapshot;
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fushi_scan_group_inv_');
  });

  tearDown(() async {
    enginePaths = const UninstalledEnginePaths();
    EpubStorage.debugBaseDirectoryOverride = null;
    if (temp.existsSync()) await temp.delete(recursive: true);
  });

  test('视频样本：首次扫描、无变化重扫与本地/网络盘归组结果完全一致，增量重扫准确追加', () async {
    final Directory videoDir = Directory(p.join(temp.path, 'videos'))
      ..createSync(recursive: true);
    for (final String show in <String>['異世界冒険記', 'Chronicle Alpha']) {
      final Directory dir = Directory(p.join(videoDir.path, show, 'Season 01'))
        ..createSync(recursive: true);
      for (int ep = 1; ep <= 3; ep++) {
        final String tag = 'S01E${ep.toString().padLeft(2, '0')}';
        File(
          p.join(dir.path, '[Sub] $show - $tag.mkv'),
        ).writeAsStringSync('$show $ep');
        File(
          p.join(dir.path, '[Sub] $show - $tag.ja.srt'),
        ).writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\nhello\n');
      }
      File(p.join(dir.path, '._junk.mkv')).writeAsStringSync('junk');
    }
    File(p.join(videoDir.path, 'Movies', 'Solo Film (2024).mp4'))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('movie');

    // 每轮增量都新增这一集，扫完删掉：下一个传输要从同一份初始样本开始。
    final File newEpisode = File(
      p.join(videoDir.path, '異世界冒険記', 'Season 01', '[Sub] 異世界冒険記 - S01E04.mkv'),
    );

    Future<_GroupingRun> scanTransport({
      required String runName,
      required String transport,
      required String rootPath,
      required Map<String, String> mounts,
    }) async {
      final Directory docs = Directory(p.join(temp.path, 'docs_$runName'))
        ..createSync(recursive: true);
      enginePaths = FixedEnginePaths(
        documents: docs,
        support: docs,
        temp: docs,
      );
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      try {
        final SourceLibraryScanner scanner = SourceLibraryScanner(
          db,
          host: _TestHost(mounts),
          transcribeAudiobook: null,
          requestVideoContentFullHash: () {},
        );
        final int id = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: runName,
            mediaKind: 'video',
            rootPath: rootPath,
            transport: Value(transport),
            createdAt: 1,
          ),
        );
        final SourceLibraryRow source = (await db.getMediaSourceById(id))!;
        final SourceScanSummary s1 = await scanner.scan(source);
        expect(s1.error, isNull);
        expect(s1.discoveredPaths, hasLength(7));
        final Map<String, List<String>> snap1 = await _collectionSnapshot(db);

        // 无变化重扫：合集与有序成员必须逐项一致。
        final SourceScanSummary s2 = await scanner.scan(source);
        expect(s2.error, isNull);
        expect(s2.importedMediaCount, 0);
        expect(await _collectionSnapshot(db), equals(snap1));

        newEpisode.writeAsStringSync('ep4');
        final SourceScanSummary s3 = await scanner.scan(source);
        expect(s3.error, isNull);
        expect(s3.importedMediaCount, 1);
        return (first: snap1, incremental: await _collectionSnapshot(db));
      } finally {
        if (newEpisode.existsSync()) newEpisode.deleteSync();
        await db.close();
      }
    }

    final _GroupingRun localSnap = await scanTransport(
      runName: 'local_v',
      transport: 'local',
      rootPath: videoDir.path,
      mounts: const <String, String>{},
    );
    final _GroupingRun netSnap = await scanTransport(
      runName: 'net_v',
      transport: 'webdav',
      rootPath: 'https://nas.local/webdav/videos',
      mounts: <String, String>{
        'https://nas.local/webdav/videos': videoDir.path,
      },
    );

    // 集序与成员写死成字面量：只比「本地 == 网络」的话，两边一起排错也是绿的。
    const List<String> alpha = <String>[
      '[Sub] Chronicle Alpha - S01E01',
      '[Sub] Chronicle Alpha - S01E02',
      '[Sub] Chronicle Alpha - S01E03',
    ];
    const List<String> isekai = <String>[
      '[Sub] 異世界冒険記 - S01E01',
      '[Sub] 異世界冒険記 - S01E02',
      '[Sub] 異世界冒険記 - S01E03',
    ];
    for (final _GroupingRun run in <_GroupingRun>[localSnap, netSnap]) {
      expect(run.first, <String, List<String>>{
        '異世界冒険記': isekai,
        'Chronicle Alpha': alpha,
      });
      expect(run.incremental, <String, List<String>>{
        '異世界冒険記': <String>[...isekai, '[Sub] 異世界冒険記 - S01E04'],
        'Chronicle Alpha': alpha,
      });
    }
  });

  test('书籍与漫画样本：本地与网络盘首次/无变化/增量重扫系列归组一致，且拆卷与散书边界稳定', () async {
    final Directory bookDir = Directory(p.join(temp.path, 'books'))
      ..createSync(recursive: true);
    for (int v = 1; v <= 3; v++) {
      _writeEpub(
        p.join(bookDir.path, '銀河転生録', 'v0$v.epub'),
        title: '銀河転生録 第$v巻',
        seriesName: '銀河転生録',
        seriesIndex: v,
      );
    }
    _writeEpub(p.join(bookDir.path, 'solo.epub'), title: '単発短編集');

    final Directory mangaDir = Directory(p.join(temp.path, 'manga'))
      ..createSync(recursive: true);
    Directory volumeDir(int v) =>
        Directory(p.join(mangaDir.path, '漫画シリーズ', 'Vol0$v'));
    void writeVolume(int v) {
      final Directory vol = volumeDir(v)..createSync(recursive: true);
      File(p.join(vol.path, 'p001.png')).writeAsBytesSync(_kMinimalPng);
      File(p.join(vol.path, 'p002.png')).writeAsBytesSync(_kMinimalPng);
    }

    for (int v = 1; v <= 3; v++) {
      writeVolume(v);
    }

    // 增量：同系列新增第 4 卷，扫完删掉（下一个传输要从同一份初始样本开始）。
    final File newBook = File(p.join(bookDir.path, '銀河転生録', 'v04.epub'));
    void addFourth(SourceLibraryKind kind) => kind == SourceLibraryKind.book
        ? _writeEpub(
            newBook.path,
            title: '銀河転生録 第4巻',
            seriesName: '銀河転生録',
            seriesIndex: 4,
          )
        : writeVolume(4);
    void removeFourth() {
      if (newBook.existsSync()) newBook.deleteSync();
      final Directory vol = volumeDir(4);
      if (vol.existsSync()) vol.deleteSync(recursive: true);
    }

    Future<_GroupingRun> runKind({
      required String runName,
      required SourceLibraryKind kind,
      required String transport,
      required String rootPath,
      required Map<String, String> mounts,
    }) async {
      final Directory docs = Directory(p.join(temp.path, 'docs_$runName'))
        ..createSync(recursive: true);
      enginePaths = FixedEnginePaths(
        documents: docs,
        support: docs,
        temp: docs,
      );
      EpubStorage.debugBaseDirectoryOverride = null;
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      try {
        final SourceLibraryScanner scanner = SourceLibraryScanner(
          db,
          host: _TestHost(mounts),
          transcribeAudiobook: null,
          requestVideoContentFullHash: () {},
        );
        final int id = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: runName,
            mediaKind: kind.dbValue,
            rootPath: rootPath,
            transport: Value(transport),
            createdAt: 1,
          ),
        );
        final SourceLibraryRow source = (await db.getMediaSourceById(id))!;
        final SourceScanSummary s1 = await scanner.scan(source);
        expect(s1.error, isNull);
        final Map<String, List<String>> snap1 = await _collectionSnapshot(db);
        final SourceScanSummary s2 = await scanner.scan(source);
        expect(s2.error, isNull);
        expect(s2.importedMediaCount, 0);
        expect(await _collectionSnapshot(db), equals(snap1));

        addFourth(kind);
        final SourceScanSummary s3 = await scanner.scan(source);
        expect(s3.error, isNull);
        expect(s3.importedMediaCount, 1);
        return (first: snap1, incremental: await _collectionSnapshot(db));
      } finally {
        removeFourth();
        await db.close();
      }
    }

    final _GroupingRun localBook = await runKind(
      runName: 'local_b',
      kind: SourceLibraryKind.book,
      transport: 'local',
      rootPath: bookDir.path,
      mounts: const <String, String>{},
    );
    final _GroupingRun netBook = await runKind(
      runName: 'net_b',
      kind: SourceLibraryKind.book,
      transport: 'webdav',
      rootPath: 'https://nas.local/webdav/books',
      mounts: <String, String>{'https://nas.local/webdav/books': bookDir.path},
    );
    const List<String> volumes = <String>[
      '銀河転生録 第1巻',
      '銀河転生録 第2巻',
      '銀河転生録 第3巻',
    ];
    for (final _GroupingRun run in <_GroupingRun>[localBook, netBook]) {
      expect(run.first, <String, List<String>>{'銀河転生録': volumes});
      expect(run.incremental, <String, List<String>>{
        '銀河転生録': <String>[...volumes, '銀河転生録 第4巻'],
      });
    }

    final _GroupingRun localManga = await runKind(
      runName: 'local_m',
      kind: SourceLibraryKind.manga,
      transport: 'local',
      rootPath: mangaDir.path,
      mounts: const <String, String>{},
    );
    final _GroupingRun netManga = await runKind(
      runName: 'net_m',
      kind: SourceLibraryKind.manga,
      transport: 'webdav',
      rootPath: 'https://nas.local/webdav/manga',
      mounts: <String, String>{'https://nas.local/webdav/manga': mangaDir.path},
    );
    const List<String> mangaVolumes = <String>[
      '漫画シリーズ Vol01',
      '漫画シリーズ Vol02',
      '漫画シリーズ Vol03',
    ];
    for (final _GroupingRun run in <_GroupingRun>[localManga, netManga]) {
      expect(run.first, <String, List<String>>{'漫画シリーズ': mangaVolumes});
      expect(run.incremental, <String, List<String>>{
        '漫画シリーズ': <String>[...mangaVolumes, '漫画シリーズ Vol04'],
      });
    }
  });
}
