// #5558 第一步：大书库 / 大视频库 / 大漫画库来源扫描与归组性能测量脚本。
//
// 覆盖：
// - 三类媒体库：视频（多季/多集 + 同名外挂字幕 + 散片 + 垃圾条目）、书籍（多卷系列 EPUB + 散书）、
//   漫画（系列/卷纯页图目录 + `.mokuro` 卷，万级页图文件）；
// - 三种扫描场景：首次扫描（first_scan）、无变化重扫（clean_rescan）、
//   只改/增少量文件增量重扫（incremental_rescan）；
// - 两种传输对照：本地磁盘（真实临时目录 + LocalSourceFileSystem）与网络盘
//   （模拟 WebDAV/NAS 逐目录 PROPFIND RTT 与按需下载 RTT 的 SourceFileSystem）；
// - 分阶段拆解耗时：
//   1. 遍历目录（walk：`listFiles`）
//   2. 过滤与规划/解析（classify：`classifySourceListingInBackground`，另附纯计算直跑耗时）
//   3. 归组（group：`VideoFolderGroupCoordinator` / `BookSeriesGrouper` + 纯函数分组微基准）
//   4. 入库与写库（import/db：SQL 查询/写/批量/提交次数 + 主 isolate 最长阻塞 maxBlockMs）。
//
// 用法（在 packages/fushi_engine 下；建议同时跑 JIT 与 AOT `dart compile exe`）：
//   dart run benchmark/library_scan_benchmark.dart
//   dart run benchmark/library_scan_benchmark.dart --quick
//   dart run benchmark/library_scan_benchmark.dart \
//     --video-shows=60 --episodes-per-show=24 \
//     --book-series=40 --volumes-per-series=10 \
//     --manga-series=30 --manga-volumes=10 --pages-per-volume=40 \
//     --network-dir-rtt-ms=8 --network-file-rtt-ms=2
//
// 离线基准：在临时目录里自建库与宿主路径，用的正是测试那几个入口，不连任何真实数据。
// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart'
    show
        ApplyInterceptor,
        BatchedStatements,
        QueryExecutor,
        QueryInterceptor,
        TransactionExecutor,
        Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/collections/book_series_grouper.dart';
import 'package:fushi_engine/media/collections/book_series_key.dart';
import 'package:fushi_engine/media/library_scan/library_scan_host.dart';
import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart';
import 'package:fushi_engine/media/manga/manga_folder_plan.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/metadata/video_source_metadata_indexer.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_engine/media/video/video_folder_group_coordinator.dart';
import 'package:path/path.dart' as p;

/// SQL 执行计数拦截器（独立内置，避免 benchmark 跨目录引用 test/）。
final class QueryCounter extends QueryInterceptor {
  final List<String> selects = <String>[];
  final List<String> writes = <String>[];
  int rows = 0;
  int transactions = 0;
  int commits = 0;
  int batches = 0;

  int get roundTrips => selects.length + writes.length + batches + transactions;

  void reset() {
    selects.clear();
    writes.clear();
    rows = 0;
    transactions = 0;
    commits = 0;
    batches = 0;
  }

  @override
  TransactionExecutor beginTransaction(QueryExecutor parent) {
    transactions++;
    if (parent is! TransactionExecutor) commits++;
    return super.beginTransaction(parent);
  }

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) {
    batches++;
    return super.runBatched(executor, statements);
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    selects.add(statement);
    final List<Map<String, Object?>> result = await super.runSelect(
      executor,
      statement,
      args,
    );
    rows += result.length;
    return result;
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    writes.add(statement);
    return super.runInsert(executor, statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    writes.add(statement);
    return super.runUpdate(executor, statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    writes.add(statement);
    return super.runDelete(executor, statement, args);
  }
}

class _BenchConfig {
  const _BenchConfig({
    required this.videoShows,
    required this.episodesPerShow,
    required this.standaloneMovies,
    required this.bookSeries,
    required this.volumesPerSeries,
    required this.standaloneBooks,
    required this.mangaSeries,
    required this.mangaVolumesPerSeries,
    required this.pagesPerMangaVolume,
    required this.mokuroVolumes,
    required this.networkDirRttMs,
    required this.networkFileRttMs,
    required this.networkListingConcurrency,
    required this.includeLocal,
    required this.includeNetwork,
  });

  final int videoShows;
  final int episodesPerShow;
  final int standaloneMovies;
  final int bookSeries;
  final int volumesPerSeries;
  final int standaloneBooks;
  final int mangaSeries;
  final int mangaVolumesPerSeries;
  final int pagesPerMangaVolume;
  final int mokuroVolumes;
  final int networkDirRttMs;
  final int networkFileRttMs;
  final int networkListingConcurrency;
  final bool includeLocal;
  final bool includeNetwork;

  static _BenchConfig parse(List<String> args) {
    final bool quick = args.contains('--quick');
    int readInt(String name, int fallback) {
      final String prefix = '--$name=';
      for (final String arg in args) {
        if (arg.startsWith(prefix)) {
          return int.parse(arg.substring(prefix.length));
        }
      }
      return fallback;
    }

    return _BenchConfig(
      videoShows: readInt('video-shows', quick ? 12 : 60),
      episodesPerShow: readInt('episodes-per-show', quick ? 12 : 24),
      standaloneMovies: readInt('standalone-movies', quick ? 10 : 60),
      bookSeries: readInt('book-series', quick ? 10 : 25),
      volumesPerSeries: readInt('volumes-per-series', quick ? 6 : 10),
      standaloneBooks: readInt('standalone-books', quick ? 10 : 50),
      mangaSeries: readInt('manga-series', quick ? 6 : 20),
      mangaVolumesPerSeries: readInt('manga-volumes', quick ? 5 : 10),
      pagesPerMangaVolume: readInt('pages-per-volume', quick ? 12 : 50),
      mokuroVolumes: readInt('mokuro-volumes', quick ? 4 : 10),
      networkDirRttMs: readInt('network-dir-rtt-ms', quick ? 2 : 8),
      networkFileRttMs: readInt('network-file-rtt-ms', quick ? 1 : 2),
      networkListingConcurrency: readInt(
        'net-concurrency',
        kDefaultNetworkListingConcurrency,
      ),
      includeLocal: !args.contains('--network-only'),
      includeNetwork: !args.contains('--local-only'),
    );
  }
}

class _StageTrace {
  int walkUs = 0;
  int listedFiles = 0;
  int listedDirs = 0;
  int readTextCalls = 0;
  int copyToLocalCalls = 0;
  int? _listEndUs;
  int? _beginImportUs;
  int? _videoGroupedUs;
  final Stopwatch _clock = Stopwatch();

  void reset() {
    walkUs = 0;
    listedFiles = 0;
    listedDirs = 0;
    readTextCalls = 0;
    copyToLocalCalls = 0;
    _listEndUs = null;
    _beginImportUs = null;
    _videoGroupedUs = null;
    _clock
      ..reset()
      ..start();
  }

  int nowUs() => _clock.elapsedMicroseconds;

  void markListEnd() => _listEndUs = _clock.elapsedMicroseconds;

  void markBeginImport() => _beginImportUs = _clock.elapsedMicroseconds;

  void markVideoGrouped() => _videoGroupedUs = _clock.elapsedMicroseconds;

  int get classifyUs {
    if (_listEndUs == null || _beginImportUs == null) return 0;
    return _beginImportUs! - _listEndUs!;
  }

  int importToVideoGroupedUs(int totalEndUs) {
    if (_beginImportUs == null) return 0;
    final int end = _videoGroupedUs ?? totalEndUs;
    return end - _beginImportUs!;
  }

  int postVideoGroupedUs(int totalEndUs) {
    if (_videoGroupedUs == null) return 0;
    return totalEndUs - _videoGroupedUs!;
  }
}

class _InstrumentedLocalFs implements SourceFileSystem {
  _InstrumentedLocalFs({
    required this.trace,
    required this.onUnreadableDirectory,
    required this.onDirectoryListed,
  });

  final _StageTrace trace;
  final void Function(String dirPath, FileSystemException error)?
  onUnreadableDirectory;
  final SourceListingProgressCallback? onDirectoryListed;

  @override
  bool get isLocal => true;

  @override
  Future<List<SourceFileEntry>> listFiles(
    String dirPath, {
    bool recursive = false,
  }) async {
    int dirs = 0;
    final LocalSourceFileSystem inner = LocalSourceFileSystem(
      onUnreadableDirectory: onUnreadableDirectory,
      onDirectoryListed: (String dir, int filesSoFar) {
        dirs++;
        onDirectoryListed?.call(dir, filesSoFar);
      },
    );
    final int start = trace.nowUs();
    final List<SourceFileEntry> entries = await inner.listFiles(
      dirPath,
      recursive: recursive,
    );
    trace.walkUs += trace.nowUs() - start;
    trace.listedDirs += dirs;
    trace.listedFiles = entries.length;
    trace.markListEnd();
    return entries;
  }

  @override
  Future<List<String>> listSiblingNames(String filePath) =>
      const LocalSourceFileSystem().listSiblingNames(filePath);

  @override
  Future<String> readText(String filePath) {
    trace.readTextCalls++;
    return const LocalSourceFileSystem().readText(filePath);
  }

  @override
  Future<String> copyToLocal(String filePath, String destDir) =>
      const LocalSourceFileSystem().copyToLocal(filePath, destDir);
}

/// 模拟 WebDAV / SFTP 网络盘：底层镜像真实临时目录，保留远端路径语义（`https://nas.local/...`）
/// 与 `sizeBytes` / `modifiedAt` / `etag`，并在每次目录列举和远端读取/下载时注入可配置 RTT。
class _SimulatedNetworkFs implements SourceFileSystem, SourceByteReader {
  _SimulatedNetworkFs({
    required this.localRoot,
    required this.remoteRoot,
    required this.trace,
    required this.dirRtt,
    required this.fileRtt,
    this.maxListingConcurrency = kDefaultNetworkListingConcurrency,
  });

  final String localRoot;
  final String remoteRoot;
  final _StageTrace trace;
  final Duration dirRtt;
  final Duration fileRtt;
  final int maxListingConcurrency;

  @override
  bool get isLocal => false;

  String _toRemote(String localPath) {
    final String rel = p.relative(localPath, from: localRoot);
    final List<String> parts = p.split(rel);
    return p.url.joinAll(<String>[remoteRoot, ...parts]);
  }

  String _toLocal(String remotePath) {
    final String rel = p.url.relative(remotePath, from: remoteRoot);
    final List<String> parts = p.url.split(rel);
    return p.joinAll(<String>[localRoot, ...parts]);
  }

  Future<void> _sleep(Duration d) async {
    if (d > Duration.zero) await Future<void>.delayed(d);
  }

  @override
  Future<List<SourceFileEntry>> listFiles(
    String dirPath, {
    bool recursive = false,
  }) async {
    final int start = trace.nowUs();
    final String baseLocal = _toLocal(dirPath);
    int dirs = 0;
    final List<SourceFileEntry> out = await walkSourceDirectoriesConcurrently(
      rootDir: baseLocal,
      recursive: recursive,
      maxConcurrency: maxListingConcurrency,
      listDirectory: (String current) async {
        dirs++;
        // 真实 WebDAV PROPFIND Depth:1 / SFTP readdir：每个子目录至少一次网络往返。
        await _sleep(dirRtt);
        final List<SourceFileEntry> entries = <SourceFileEntry>[];
        final List<String> subdirs = <String>[];
        await for (final FileSystemEntity e in Directory(
          current,
        ).list(followLinks: false)) {
          if (e is File) {
            final FileStat stat = e.statSync();
            final String remote = _toRemote(e.path);
            final int mtimeMs = stat.modified.toUtc().millisecondsSinceEpoch;
            entries.add(
              SourceFileEntry(
                name: p.basename(e.path),
                path: remote,
                isDirectory: false,
                sizeBytes: stat.size,
                modifiedAt: mtimeMs,
                etag: '"${stat.size}-$mtimeMs"',
              ),
            );
          } else if (e is Directory) {
            if (recursive) {
              subdirs.add(e.path);
            } else {
              entries.add(
                SourceFileEntry(
                  name: p.basename(e.path),
                  path: _toRemote(e.path),
                  isDirectory: true,
                ),
              );
            }
          }
        }
        return (entries: entries, subdirs: subdirs);
      },
    );
    trace.walkUs += trace.nowUs() - start;
    trace.listedDirs += dirs;
    trace.listedFiles = out.length;
    trace.markListEnd();
    return out;
  }

  @override
  Future<List<String>> listSiblingNames(String filePath) async {
    await _sleep(dirRtt);
    final Directory parent = File(_toLocal(filePath)).parent;
    if (!await parent.exists()) return const <String>[];
    return <String>[
      await for (final FileSystemEntity e in parent.list(followLinks: false))
        if (e is File) p.basename(e.path),
    ];
  }

  @override
  Future<String> readText(String filePath) async {
    trace.readTextCalls++;
    await _sleep(fileRtt);
    return File(_toLocal(filePath)).readAsString();
  }

  @override
  Future<String> copyToLocal(String filePath, String destDir) async {
    trace.copyToLocalCalls++;
    await _sleep(fileRtt);
    final File src = File(_toLocal(filePath));
    final String dst = p.join(destDir, p.url.basename(filePath));
    await src.copy(dst);
    return dst;
  }

  @override
  Future<Uint8List> readRange(String filePath, int offset, int length) async {
    trace.readTextCalls++;
    await _sleep(fileRtt);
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
  Future<Uint8List> readBytes(String filePath) async {
    trace.readTextCalls++;
    await _sleep(fileRtt);
    return File(_toLocal(filePath)).readAsBytes();
  }
}

class _TracingActivity extends SourceScanLocks {
  _TracingActivity(this.trace);

  final _StageTrace trace;

  @override
  void beginImport(int sourceId, int total) {
    trace.markBeginImport();
  }
}

class _TracingTransport implements SourceTransportPort {
  _TracingTransport({
    required this.trace,
    required this.remoteMounts,
    required this.dirRtt,
    required this.fileRtt,
    required this.networkListingConcurrency,
  });

  final _StageTrace trace;
  final Map<String, String> remoteMounts;
  final Duration dirRtt;
  final Duration fileRtt;
  final int networkListingConcurrency;

  @override
  Future<OpenedSourceFileSystem> open(
    SourceLibraryRow source, {
    required bool streamNamespace,
    void Function(String dirPath, Object error)? onUnreadableDirectory,
    SourceListingProgressCallback? onDirectoryListed,
  }) async {
    if (source.transport == 'local') {
      return (
        files: _InstrumentedLocalFs(
          trace: trace,
          onUnreadableDirectory: onUnreadableDirectory == null
              ? null
              : (String dir, FileSystemException err) =>
                    onUnreadableDirectory(dir, err),
          onDirectoryListed: onDirectoryListed,
        ),
        scanRoot: source.rootPath,
        close: () async {},
      );
    }
    final String localRoot = remoteMounts[source.rootPath]!;
    return (
      files: _SimulatedNetworkFs(
        localRoot: localRoot,
        remoteRoot: source.rootPath,
        trace: trace,
        dirRtt: dirRtt,
        fileRtt: fileRtt,
        maxListingConcurrency: networkListingConcurrency,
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

class _BenchHost implements LibraryScanHost {
  _BenchHost({
    required this.trace,
    required Map<String, String> remoteMounts,
    required Duration dirRtt,
    required Duration fileRtt,
    required int networkListingConcurrency,
  }) : _activity = _TracingActivity(trace),
       _transport = _TracingTransport(
         trace: trace,
         remoteMounts: remoteMounts,
         dirRtt: dirRtt,
         fileRtt: fileRtt,
         networkListingConcurrency: networkListingConcurrency,
       );

  final _StageTrace trace;
  final _TracingActivity _activity;
  final _TracingTransport _transport;

  @override
  LibraryHost get host => LibraryHost.app;

  @override
  bool get claimsUnsourcedRows => false;

  @override
  SourceScanActivityPort get activity => _activity;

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
  void onVideoGrouped(List<int> collectionIds) {
    trace.markVideoGrouped();
  }

  @override
  String get preferredSubtitleLanguage => 'ja';

  @override
  SourceMissingPrune get prune => const SourceMissingPrune(enabled: false);
}

class _ScanMetrics {
  const _ScanMetrics({
    required this.label,
    required this.totalMs,
    required this.walkMs,
    required this.classifyMs,
    required this.importAndGroupMs,
    required this.postGroupMs,
    required this.maxBlockMs,
    required this.listedFiles,
    required this.listedDirs,
    required this.discovered,
    required this.imported,
    required this.selects,
    required this.writes,
    required this.batches,
    required this.commits,
    required this.rows,
    required this.readTextCalls,
    required this.copyToLocalCalls,
    this.error,
  });

  final String label;
  final double totalMs;
  final double walkMs;
  final double classifyMs;
  final double importAndGroupMs;
  final double postGroupMs;
  final double maxBlockMs;
  final int listedFiles;
  final int listedDirs;
  final int discovered;
  final int imported;
  final int selects;
  final int writes;
  final int batches;
  final int commits;
  final int rows;
  final int readTextCalls;
  final int copyToLocalCalls;
  final String? error;

  void printRow() {
    final String netInfo = (readTextCalls > 0 || copyToLocalCalls > 0)
        ? ' | read=$readTextCalls dl=$copyToLocalCalls'
        : '';
    final String errInfo = error == null ? '' : ' | ERROR=$error';
    stdout.writeln(
      '  ${label.padRight(22)} '
      'total=${totalMs.toStringAsFixed(1).padLeft(7)}ms  '
      'walk=${walkMs.toStringAsFixed(1).padLeft(6)}ms  '
      'classify=${classifyMs.toStringAsFixed(1).padLeft(6)}ms  '
      'import+grp=${importAndGroupMs.toStringAsFixed(1).padLeft(7)}ms  '
      'post=${postGroupMs.toStringAsFixed(1).padLeft(6)}ms  '
      'uiGap=${maxBlockMs.toStringAsFixed(1).padLeft(5)}ms | '
      'files=$listedFiles dirs=$listedDirs disc=$discovered imp=$imported | '
      'sql(sel=$selects wr=$writes bat=$batches com=$commits rows=$rows)'
      '$netInfo$errInfo',
    );
  }
}

/// 最小合法 20×40 PNG（用于合成万级漫画页图，不引入 `package:image`）。
final Uint8List _kMinimalPng = _buildMinimalPng(20, 40);

Uint8List _buildMinimalPng(int width, int height) {
  final BytesBuilder rawScanlines = BytesBuilder(copy: false);
  final Uint8List row = Uint8List(1 + width * 3); // filter=0, RGB=0
  for (int y = 0; y < height; y++) {
    rawScanlines.add(row);
  }
  final List<int> compressed = ZLibCodec().encode(rawScanlines.takeBytes());

  void writeChunk(BytesBuilder out, String type, List<int> data) {
    final ByteData len = ByteData(4)..setUint32(0, data.length);
    out.add(len.buffer.asUint8List());
    final List<int> typeBytes = ascii.encode(type);
    out.add(typeBytes);
    out.add(data);
    final int crc = _crc32(<int>[...typeBytes, ...data]);
    final ByteData crcBytes = ByteData(4)..setUint32(0, crc);
    out.add(crcBytes.buffer.asUint8List());
  }

  final BytesBuilder out = BytesBuilder(copy: false);
  out.add(const <int>[137, 80, 78, 71, 13, 10, 26, 10]);
  final ByteData ihdr = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 2) // RGB
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  writeChunk(out, 'IHDR', ihdr.buffer.asUint8List());
  writeChunk(out, 'IDAT', compressed);
  writeChunk(out, 'IEND', const <int>[]);
  return out.takeBytes();
}

final List<int> _kCrc32Table = List<int>.generate(256, (int n) {
  int c = n;
  for (int k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
  }
  return c;
});

int _crc32(List<int> bytes) {
  int crc = 0xffffffff;
  for (final int b in bytes) {
    crc = _kCrc32Table[(crc ^ b) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

/// 最小无压缩（STORE）ZIP 生成器：零 `package:archive` 依赖，生成合法 EPUB 极快。
Uint8List _buildStoreZip(Map<String, Uint8List> files) {
  final BytesBuilder body = BytesBuilder(copy: false);
  final BytesBuilder central = BytesBuilder(copy: false);
  int offset = 0;
  int count = 0;

  for (final MapEntry<String, Uint8List> entry in files.entries) {
    final Uint8List nameBytes = utf8.encode(entry.key);
    final Uint8List data = entry.value;
    final int crc = _crc32(data);

    final ByteData local = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 0x0800, Endian.little) // UTF-8
      ..setUint16(8, 0, Endian.little) // STORE
      ..setUint32(14, crc, Endian.little)
      ..setUint32(18, data.length, Endian.little)
      ..setUint32(22, data.length, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little)
      ..setUint16(28, 0, Endian.little);
    body.add(local.buffer.asUint8List());
    body.add(nameBytes);
    body.add(data);

    final ByteData cd = ByteData(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(8, 0x0800, Endian.little)
      ..setUint16(10, 0, Endian.little)
      ..setUint32(16, crc, Endian.little)
      ..setUint32(20, data.length, Endian.little)
      ..setUint32(24, data.length, Endian.little)
      ..setUint16(28, nameBytes.length, Endian.little)
      ..setUint32(42, offset, Endian.little);
    central.add(cd.buffer.asUint8List());
    central.add(nameBytes);

    offset += 30 + nameBytes.length + data.length;
    count++;
  }

  final Uint8List cdBytes = central.takeBytes();
  final ByteData eocd = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, count, Endian.little)
    ..setUint16(10, count, Endian.little)
    ..setUint32(12, cdBytes.length, Endian.little)
    ..setUint32(16, offset, Endian.little);

  final BytesBuilder out = BytesBuilder(copy: false)
    ..add(body.takeBytes())
    ..add(cdBytes)
    ..add(eocd.buffer.asUint8List());
  return out.takeBytes();
}

const String _kContainerXml =
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<container version="1.0" '
    'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
    '<rootfiles><rootfile full-path="OEBPS/content.opf" '
    'media-type="application/oebps-package+xml"/></rootfiles></container>';

void _writeSyntheticEpub(
  String path, {
  required String title,
  String? seriesName,
  int? seriesIndex,
  String bodyExtra = '',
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
      '<dc:title>$title</dc:title>'
      '<dc:language>ja</dc:language>'
      '$seriesMeta'
      '</metadata>'
      '<manifest><item id="c1" href="chapter.xhtml" '
      'media-type="application/xhtml+xml"/></manifest>'
      '<spine><itemref idref="c1"/></spine></package>';
  final String xhtml =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>$title</title></head>'
      '<body><p>吾輩は猫である。名前はまだ無い。$bodyExtra</p></body></html>';
  final Uint8List bytes = _buildStoreZip(<String, Uint8List>{
    'META-INF/container.xml': utf8.encode(_kContainerXml),
    'OEBPS/content.opf': utf8.encode(opf),
    'OEBPS/chapter.xhtml': utf8.encode(xhtml),
  });
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(bytes);
}

const String _kSampleSrt =
    '1\n00:00:01,000 --> 00:00:03,500\nおはようございます。\n\n'
    '2\n00:00:04,000 --> 00:00:06,500\n今日もいい天気ですね。\n';

void _generateVideoFixture(Directory root, _BenchConfig cfg) {
  root.createSync(recursive: true);
  for (int s = 0; s < cfg.videoShows; s++) {
    final String idx = (s + 1).toString().padLeft(3, '0');
    final String showName = s.isEven ? '異世界冒険記 $idx' : 'Chronicle Series $idx';
    final int seasons = cfg.episodesPerShow >= 24 ? 2 : 1;
    final int epsPerSeason = cfg.episodesPerShow ~/ seasons;
    for (int season = 1; season <= seasons; season++) {
      final Directory dir = Directory(
        p.join(
          root.path,
          showName,
          'Season ${season.toString().padLeft(2, '0')}',
        ),
      )..createSync(recursive: true);
      for (int ep = 1; ep <= epsPerSeason; ep++) {
        final String epTag =
            'S${season.toString().padLeft(2, '0')}'
            'E${ep.toString().padLeft(2, '0')}';
        final String stem = '[SubGroup] $showName - $epTag [1080p]';
        File(
          p.join(dir.path, '$stem.mkv'),
        ).writeAsStringSync('v:$s:$season:$ep');
        File(p.join(dir.path, '$stem.ja.srt')).writeAsStringSync(_kSampleSrt);
      }
      // 模拟 macOS 垃圾文件（必须被过滤，不入库）。
      File(p.join(dir.path, '._junk_$season.mkv')).writeAsStringSync('junk');
    }
  }
  final Directory movies = Directory(p.join(root.path, 'Movies'))
    ..createSync(recursive: true);
  for (int m = 0; m < cfg.standaloneMovies; m++) {
    final String idx = (m + 1).toString().padLeft(3, '0');
    File(
      p.join(movies.path, 'Standalone Film $idx (2024).mp4'),
    ).writeAsStringSync('movie:$m');
  }
  File(p.join(root.path, '.fushi-incoming', 'downloading.mkv'))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync('partial');
}

void _mutateVideoFixture(Directory root) {
  final Directory dir = Directory(p.join(root.path, '異世界冒険記 001', 'Season 01'))
    ..createSync(recursive: true);
  File(
    p.join(dir.path, '[SubGroup] 異世界冒険記 001 - S01E98 [1080p].mkv'),
  ).writeAsStringSync('v:new:98');
  File(
    p.join(dir.path, '[SubGroup] 異世界冒険記 001 - S01E98 [1080p].ja.srt'),
  ).writeAsStringSync(_kSampleSrt);
  File(
    p.join(dir.path, '[SubGroup] 異世界冒険記 001 - S01E99 [1080p].mkv'),
  ).writeAsStringSync('v:new:99');
  File(
    p.join(root.path, 'Movies', 'Brand New Movie (2026).mkv'),
  ).writeAsStringSync('movie:new');
}

void _generateBookFixture(Directory root, _BenchConfig cfg) {
  root.createSync(recursive: true);
  for (int s = 0; s < cfg.bookSeries; s++) {
    final String idx = (s + 1).toString().padLeft(3, '0');
    final String series = s.isEven ? '銀河転生録 $idx' : 'Starlight Novel $idx';
    final Directory dir = Directory(p.join(root.path, series))
      ..createSync(recursive: true);
    for (int v = 1; v <= cfg.volumesPerSeries; v++) {
      final String title = '$series 第$v巻';
      _writeSyntheticEpub(
        p.join(dir.path, '${series}_v${v.toString().padLeft(2, '0')}.epub'),
        title: title,
        seriesName: s % 3 == 0 ? series : null,
        seriesIndex: s % 3 == 0 ? v : null,
      );
    }
    File(p.join(dir.path, '._junk.epub')).writeAsStringSync('junk');
  }
  final Directory singles = Directory(p.join(root.path, 'Standalone'))
    ..createSync(recursive: true);
  for (int b = 0; b < cfg.standaloneBooks; b++) {
    final String idx = (b + 1).toString().padLeft(3, '0');
    _writeSyntheticEpub(
      p.join(singles.path, 'Standalone_Book_$idx.epub'),
      title: '単発短編集 $idx',
    );
  }
}

void _mutateBookFixture(Directory root) {
  final Directory dir = Directory(p.join(root.path, '銀河転生録 001'))
    ..createSync(recursive: true);
  _writeSyntheticEpub(
    p.join(dir.path, '銀河転生録 001_v98.epub'),
    title: '銀河転生録 001 第98巻',
    seriesName: '銀河転生録 001',
    seriesIndex: 98,
  );
  _writeSyntheticEpub(
    p.join(dir.path, '銀河転生録 001_v99.epub'),
    title: '銀河転生録 001 第99巻',
    seriesName: '銀河転生録 001',
    seriesIndex: 99,
  );
  // 修改已有第 1 卷内容，触发变更检测路径。
  _writeSyntheticEpub(
    p.join(dir.path, '銀河転生録 001_v01.epub'),
    title: '銀河転生録 001 第1巻',
    seriesName: '銀河転生録 001',
    seriesIndex: 1,
    bodyExtra: '改訂版テキスト。',
  );
}

void _generateMangaFixture(Directory root, _BenchConfig cfg) {
  root.createSync(recursive: true);
  for (int s = 0; s < cfg.mangaSeries; s++) {
    final String idx = (s + 1).toString().padLeft(3, '0');
    final String series = '漫画シリーズ $idx';
    for (int v = 1; v <= cfg.mangaVolumesPerSeries; v++) {
      final Directory volDir = Directory(
        p.join(root.path, series, 'Vol${v.toString().padLeft(2, '0')}'),
      )..createSync(recursive: true);
      for (int page = 1; page <= cfg.pagesPerMangaVolume; page++) {
        File(
          p.join(volDir.path, 'p${page.toString().padLeft(3, '0')}.png'),
        ).writeAsBytesSync(_kMinimalPng);
      }
    }
  }
  for (int m = 0; m < cfg.mokuroVolumes; m++) {
    final String idx = (m + 1).toString().padLeft(3, '0');
    final String title = 'Mokuro単巻 $idx';
    final Directory volDir = Directory(p.join(root.path, 'Mokuro', title))
      ..createSync(recursive: true);
    final Directory imgDir = Directory(p.join(volDir.path, 'images'))
      ..createSync(recursive: true);
    final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
    for (int page = 1; page <= 10; page++) {
      final String name = 'p${page.toString().padLeft(3, '0')}.png';
      File(p.join(imgDir.path, name)).writeAsBytesSync(_kMinimalPng);
      pages.add(<String, Object?>{
        'img_width': 20,
        'img_height': 40,
        'img_path': 'images/$name',
        'blocks': const <Object?>[],
      });
    }
    File(p.join(volDir.path, '$title.mokuro')).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'version': '0.2.0',
        'title': title,
        'pages': pages,
      }),
    );
  }
}

void _mutateMangaFixture(Directory root) {
  final Directory newVol = Directory(p.join(root.path, '漫画シリーズ 001', 'Vol99'))
    ..createSync(recursive: true);
  for (int page = 1; page <= 12; page++) {
    File(
      p.join(newVol.path, 'p${page.toString().padLeft(3, '0')}.png'),
    ).writeAsBytesSync(_kMinimalPng);
  }
  // 已有卷新增 1 页（触发本地签名变化 + 原地更新检查）。
  final Directory existingVol = Directory(
    p.join(root.path, '漫画シリーズ 001', 'Vol01'),
  );
  if (existingVol.existsSync()) {
    File(p.join(existingVol.path, 'p999.png')).writeAsBytesSync(_kMinimalPng);
  }
}

Future<double> _measureIdleTimerGapMs() async {
  final List<int> samples = <int>[];
  for (int r = 0; r < 3; r++) {
    final Stopwatch tick = Stopwatch()..start();
    int maxGap = 0;
    int last = 0;
    final Timer timer = Timer.periodic(const Duration(milliseconds: 1), (_) {
      final int now = tick.elapsedMicroseconds;
      if (now - last > maxGap) maxGap = now - last;
      last = now;
    });
    await Future<void>.delayed(const Duration(milliseconds: 300));
    timer.cancel();
    samples.add(maxGap);
  }
  samples.sort();
  return samples[1] / 1000.0;
}

Future<_ScanMetrics> _runTimedScan({
  required String label,
  required SourceLibraryScanner scanner,
  required SourceLibraryRow source,
  required _StageTrace trace,
  required QueryCounter counter,
}) async {
  trace.reset();
  counter.reset();
  final Stopwatch tick = Stopwatch()..start();
  int maxGapUs = 0;
  int lastTickUs = 0;
  final Timer uiProbe = Timer.periodic(const Duration(milliseconds: 1), (_) {
    final int now = tick.elapsedMicroseconds;
    if (now - lastTickUs > maxGapUs) maxGapUs = now - lastTickUs;
    lastTickUs = now;
  });
  final Stopwatch total = Stopwatch()..start();
  final SourceScanSummary summary = await scanner.scan(source);
  total.stop();
  final int totalEndUs = trace.nowUs();
  await Future<void>.delayed(const Duration(milliseconds: 5));
  uiProbe.cancel();

  return _ScanMetrics(
    label: label,
    totalMs: total.elapsedMicroseconds / 1000.0,
    walkMs: trace.walkUs / 1000.0,
    classifyMs: trace.classifyUs / 1000.0,
    importAndGroupMs: trace.importToVideoGroupedUs(totalEndUs) / 1000.0,
    postGroupMs: trace.postVideoGroupedUs(totalEndUs) / 1000.0,
    maxBlockMs: maxGapUs / 1000.0,
    listedFiles: trace.listedFiles,
    listedDirs: trace.listedDirs,
    discovered: summary.discoveredPaths.length,
    imported: summary.importedMediaCount,
    selects: counter.selects.length,
    writes: counter.writes.length,
    batches: counter.batches,
    commits: counter.commits,
    rows: counter.rows,
    readTextCalls: trace.readTextCalls,
    copyToLocalCalls: trace.copyToLocalCalls,
    error: summary.error,
  );
}

Future<FushiDatabase> _openBenchDb(File dbFile, QueryCounter counter) async {
  final FushiDatabase db = FushiDatabase.forTesting(
    NativeDatabase.createInBackground(
      dbFile,
      setup: (rawDb) {
        rawDb.execute('PRAGMA journal_mode=WAL;');
        rawDb.execute('PRAGMA synchronous=NORMAL;');
        rawDb.execute('PRAGMA foreign_keys=ON;');
      },
    ).interceptWith(counter),
  );
  // 触发首次建表，避免把建表开销混进首扫统计。
  await db.getAllMediaSources();
  return db;
}

double _medianMs(void Function() fn, {int runs = 5}) {
  fn(); // JIT 热身
  final List<int> samples = <int>[];
  for (int i = 0; i < runs; i++) {
    final Stopwatch sw = Stopwatch()..start();
    fn();
    sw.stop();
    samples.add(sw.elapsedMicroseconds);
  }
  samples.sort();
  return samples[samples.length ~/ 2] / 1000.0;
}

Future<double> _medianAsyncMs(
  Future<void> Function() fn, {
  int runs = 3,
}) async {
  await fn(); // 热身
  final List<int> samples = <int>[];
  for (int i = 0; i < runs; i++) {
    final Stopwatch sw = Stopwatch()..start();
    await fn();
    sw.stop();
    samples.add(sw.elapsedMicroseconds);
  }
  samples.sort();
  return samples[samples.length ~/ 2] / 1000.0;
}

Future<void> _runPureComputeMicrobench({
  required Directory videoRoot,
  required Directory bookRoot,
  required Directory mangaRoot,
}) async {
  stdout.writeln(
    '\n=== Pure-compute micro-benchmarks (warmed median, isolated, no DB) ===',
  );

  // 1. Video listing -> filter+plan inline vs background isolate -> filename parse + group
  final List<SourceFileEntry> videoListed = await const LocalSourceFileSystem()
      .listFiles(videoRoot.path, recursive: true);
  late ScanPlan vPlan;
  final double vPlanInlineMs = _medianMs(() {
    final List<SourceFileEntry> vFiltered = excludeSourceJunkEntries(
      excludeSourceIncomingEntries(
        videoListed,
        sourceRoot: videoRoot.path,
        isLocal: true,
      ),
      scanRoot: videoRoot.path,
    );
    vPlan = planScanFromFileList(
      vFiltered,
      detectBlurayDiscs: true,
      detectDvdDiscs: true,
      subtitleLanguage: 'ja',
    );
  });

  final double vPlanBgMs = await _medianAsyncMs(() async {
    await classifySourceListingInBackground(
      videoListed,
      sourceRoot: videoRoot.path,
      scanRoot: videoRoot.path,
      isLocal: true,
      detectBlurayDiscs: true,
      detectDvdDiscs: true,
      subtitleLanguage: 'ja',
    );
  });

  final List<String> videoPaths = <String>[
    for (final ScanVideoItem v in vPlan.videos) v.videoPath,
  ];
  late List<VideoGroup> videoGroups;
  final double vGroupPureMs = _medianMs(() {
    videoGroups = groupVideosIntoPlaylists(videoPaths);
  });

  stdout.writeln(
    '  video (${videoListed.length} files, ${videoPaths.length} videos -> ${videoGroups.length} groups): '
    'plan_inline=${vPlanInlineMs.toStringAsFixed(1)}ms, '
    'plan_bg_isolate=${vPlanBgMs.toStringAsFixed(1)}ms, '
    'groupVideosIntoPlaylists=${vGroupPureMs.toStringAsFixed(1)}ms',
  );

  // 2. Book listing -> filter+plan inline vs background -> parseBookSeriesKey
  final List<SourceFileEntry> bookListed = await const LocalSourceFileSystem()
      .listFiles(bookRoot.path, recursive: true);
  late ScanPlan bPlan;
  final double bPlanInlineMs = _medianMs(() {
    final List<SourceFileEntry> bFiltered = excludeSourceJunkEntries(
      excludeSourceIncomingEntries(
        bookListed,
        sourceRoot: bookRoot.path,
        isLocal: true,
      ),
      scanRoot: bookRoot.path,
    );
    bPlan = planScanFromFileList(bFiltered, includePdf: false);
  });

  final double bPlanBgMs = await _medianAsyncMs(() async {
    await classifySourceListingInBackground(
      bookListed,
      sourceRoot: bookRoot.path,
      scanRoot: bookRoot.path,
      isLocal: true,
      includePdf: false,
    );
  });

  final List<String> bookTitles = <String>[
    for (final ScanBookItem b in bPlan.books)
      p.basenameWithoutExtension(b.bookPath),
  ];
  int seriesParsed = 0;
  final double bSeriesKeyMs = _medianMs(() {
    seriesParsed = 0;
    for (final String title in bookTitles) {
      if (parseBookSeriesKey(title) != null) seriesParsed++;
    }
  });

  stdout.writeln(
    '  book  (${bookListed.length} files, ${bPlan.books.length} books, $seriesParsed series keys): '
    'plan_inline=${bPlanInlineMs.toStringAsFixed(1)}ms, '
    'plan_bg_isolate=${bPlanBgMs.toStringAsFixed(1)}ms, '
    'parseBookSeriesKey=${bSeriesKeyMs.toStringAsFixed(2)}ms',
  );

  // 3. Manga listing -> filter+plan inline vs background -> planMangaFolders
  final List<SourceFileEntry> mangaListed = await const LocalSourceFileSystem()
      .listFiles(mangaRoot.path, recursive: true);
  late List<SourceFileEntry> mFiltered;
  late ScanPlan mPlan;
  final double mPlanInlineMs = _medianMs(() {
    mFiltered = excludeSourceJunkEntries(
      excludeSourceIncomingEntries(
        mangaListed,
        sourceRoot: mangaRoot.path,
        isLocal: true,
      ),
      scanRoot: mangaRoot.path,
    );
    mPlan = planScanFromFileList(
      mFiltered,
      mangaRootPath: mangaRoot.path,
      includePdf: false,
    );
  });

  final double mPlanBgMs = await _medianAsyncMs(() async {
    await classifySourceListingInBackground(
      mangaListed,
      sourceRoot: mangaRoot.path,
      scanRoot: mangaRoot.path,
      isLocal: true,
      mangaRootPath: mangaRoot.path,
      includePdf: false,
    );
  });

  final List<String> mangaFilePaths = <String>[
    for (final SourceFileEntry e in mFiltered)
      if (!e.isDirectory) e.path,
  ];
  late MangaFolderPlan folderPlan;
  final double mFolderPlanMs = _medianMs(() {
    folderPlan = planMangaFolders(
      rootPath: mangaRoot.path,
      filePaths: mangaFilePaths,
    );
  });

  stdout.writeln(
    '  manga (${mangaListed.length} files -> '
    '${folderPlan.imageFolders.length} folders + ${folderPlan.mokuroPaths.length} mokuro): '
    'plan_inline=${mPlanInlineMs.toStringAsFixed(1)}ms, '
    'plan_bg_isolate=${mPlanBgMs.toStringAsFixed(1)}ms, '
    'planMangaFolders=${mFolderPlanMs.toStringAsFixed(1)}ms '
    '(plan total vols=${mPlan.mangaFolders.length + mPlan.mangas.length})',
  );
}

Future<void> _measureStandaloneGroupingSteps({
  required String title,
  required FushiDatabase db,
  required SourceLibraryRow source,
  required List<String> videoPaths,
  required QueryCounter counter,
}) async {
  counter.reset();
  final Stopwatch sw = Stopwatch()..start();
  if (source.mediaKind == 'video') {
    await VideoFolderGroupCoordinator(
      database: db,
      repository: VideoBookRepository(db),
    ).groupPaths(
      videoPaths: videoPaths,
      sourceId: source.id,
      groupingMode: source.videoGroupingMode,
      sourceRoot: source.rootPath,
    );
    final double groupMs = sw.elapsedMicroseconds / 1000.0;
    final int groupSql = counter.roundTrips;
    counter.reset();
    sw
      ..reset()
      ..start();
    await VideoSourceMetadataIndexer(db).index(source);
    final double indexMs = sw.elapsedMicroseconds / 1000.0;
    final int indexSql = counter.roundTrips;
    stdout.writeln(
      '  [$title rescan stage detail] '
      'VideoFolderGroupCoordinator=${groupMs.toStringAsFixed(1)}ms ($groupSql sql), '
      'VideoSourceMetadataIndexer=${indexMs.toStringAsFixed(1)}ms ($indexSql sql)',
    );
  } else {
    await BookSeriesGrouping.of(db).settle();
    final double settleMs = sw.elapsedMicroseconds / 1000.0;
    final int settleSql = counter.roundTrips;
    counter.reset();
    sw
      ..reset()
      ..start();
    await BookSeriesGrouper(db).groupAll();
    final double fullGroupMs = sw.elapsedMicroseconds / 1000.0;
    final int fullGroupSql = counter.roundTrips;
    stdout.writeln(
      '  [$title rescan stage detail] '
      'BookSeriesGrouping.settle(cached)=${settleMs.toStringAsFixed(1)}ms ($settleSql sql), '
      'BookSeriesGrouper.groupAll(forced)=${fullGroupMs.toStringAsFixed(1)}ms ($fullGroupSql sql)',
    );
  }
}

Future<void> _benchmarkSuite({
  required String suiteName,
  required SourceLibraryKind kind,
  required String transport,
  required String rootPath,
  required Map<String, String> remoteMounts,
  required Directory workDir,
  required _BenchConfig cfg,
  required void Function() mutateForIncremental,
}) async {
  stdout.writeln('\n--- $suiteName ($transport / ${kind.dbValue}) ---');
  final Directory docs = Directory(p.join(workDir.path, 'docs'))
    ..createSync(recursive: true);
  enginePaths = FixedEnginePaths(documents: docs, support: docs, temp: docs);
  EpubStorage.debugBaseDirectoryOverride = null;

  final QueryCounter counter = QueryCounter();
  final _StageTrace trace = _StageTrace();
  final FushiDatabase db = await _openBenchDb(
    File(p.join(workDir.path, 'fushi.db')),
    counter,
  );
  try {
    final _BenchHost host = _BenchHost(
      trace: trace,
      remoteMounts: remoteMounts,
      dirRtt: Duration(milliseconds: cfg.networkDirRttMs),
      fileRtt: Duration(milliseconds: cfg.networkFileRttMs),
      networkListingConcurrency: cfg.networkListingConcurrency,
    );
    final SourceLibraryScanner scanner = SourceLibraryScanner(
      db,
      host: host,
      transcribeAudiobook: null,
      requestVideoContentFullHash: () {},
    );
    final int sourceId = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: suiteName,
        mediaKind: kind.dbValue,
        rootPath: rootPath,
        transport: Value(transport),
        createdAt: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;

    final _ScanMetrics first = await _runTimedScan(
      label: '1. first_scan',
      scanner: scanner,
      source: source,
      trace: trace,
      counter: counter,
    );
    first.printRow();

    final _ScanMetrics clean = await _runTimedScan(
      label: '2. clean_rescan',
      scanner: scanner,
      source: source,
      trace: trace,
      counter: counter,
    );
    clean.printRow();

    final List<String> videoPaths = kind == SourceLibraryKind.video
        ? <String>[
            for (final VideoBookRow r in await db.allVideoBooks())
              if (rootRegistry.localPathOrEmpty(r.videoPath)
                  case final String local when local.isNotEmpty)
                local
              else if (r.videoPath case final UriPath uri)
                uri.uri,
          ]
        : const <String>[];
    await _measureStandaloneGroupingSteps(
      title: suiteName,
      db: db,
      source: source,
      videoPaths: videoPaths,
      counter: counter,
    );

    mutateForIncremental();
    final _ScanMetrics incremental = await _runTimedScan(
      label: '3. incremental_rescan',
      scanner: scanner,
      source: source,
      trace: trace,
      counter: counter,
    );
    incremental.printRow();
  } finally {
    await db.close();
  }
}

Future<void> main(List<String> args) async {
  final _BenchConfig cfg = _BenchConfig.parse(args);
  final Directory tmp = await Directory.systemTemp.createTemp(
    'fushi_scan_bench_',
  );
  try {
    stdout.writeln(
      'Fushi Library Scan Benchmark (#5558 Step 1)\n'
      'OS=${Platform.operatingSystem} '
      'Dart=${Platform.version.split(' ').first}\n'
      'Scale: video=${cfg.videoShows}x${cfg.episodesPerShow}+${cfg.standaloneMovies}movies, '
      'book=${cfg.bookSeries}x${cfg.volumesPerSeries}+${cfg.standaloneBooks}singles, '
      'manga=${cfg.mangaSeries}x${cfg.mangaVolumesPerSeries}x${cfg.pagesPerMangaVolume}pages'
      '+${cfg.mokuroVolumes}mokuro\n'
      'Simulated network RTT: dir=${cfg.networkDirRttMs}ms, '
      'file=${cfg.networkFileRttMs}ms, '
      'concurrency=${cfg.networkListingConcurrency}',
    );

    final double idleGapMs = await _measureIdleTimerGapMs();
    stdout.writeln(
      'Main-isolate 1ms Timer idle baseline: median max gap = '
      '${idleGapMs.toStringAsFixed(1)}ms',
    );

    final Stopwatch genSw = Stopwatch()..start();
    final Directory localVideo = Directory(
      p.join(tmp.path, 'fixtures', 'video'),
    );
    final Directory localBook = Directory(p.join(tmp.path, 'fixtures', 'book'));
    final Directory localManga = Directory(
      p.join(tmp.path, 'fixtures', 'manga'),
    );
    _generateVideoFixture(localVideo, cfg);
    _generateBookFixture(localBook, cfg);
    _generateMangaFixture(localManga, cfg);
    stdout.writeln(
      'Fixture generation completed in '
      '${(genSw.elapsedMicroseconds / 1000.0).toStringAsFixed(1)}ms',
    );

    if (cfg.includeLocal) {
      await _runPureComputeMicrobench(
        videoRoot: localVideo,
        bookRoot: localBook,
        mangaRoot: localManga,
      );

      // 本地盘三类库（首次 / 无变化重扫 / 增量重扫）
      await _benchmarkSuite(
        suiteName: 'Local Video',
        kind: SourceLibraryKind.video,
        transport: 'local',
        rootPath: localVideo.path,
        remoteMounts: const <String, String>{},
        workDir: Directory(p.join(tmp.path, 'run_local_video')),
        cfg: cfg,
        mutateForIncremental: () => _mutateVideoFixture(localVideo),
      );
      await _benchmarkSuite(
        suiteName: 'Local Book',
        kind: SourceLibraryKind.book,
        transport: 'local',
        rootPath: localBook.path,
        remoteMounts: const <String, String>{},
        workDir: Directory(p.join(tmp.path, 'run_local_book')),
        cfg: cfg,
        mutateForIncremental: () => _mutateBookFixture(localBook),
      );
      await _benchmarkSuite(
        suiteName: 'Local Manga',
        kind: SourceLibraryKind.manga,
        transport: 'local',
        rootPath: localManga.path,
        remoteMounts: const <String, String>{},
        workDir: Directory(p.join(tmp.path, 'run_local_manga')),
        cfg: cfg,
        mutateForIncremental: () => _mutateMangaFixture(localManga),
      );
    }

    if (cfg.includeNetwork) {
      // 网络盘用全新未变异的独立 fixture 副本，确保与本地盘输入一致。
      final Directory netVideo = Directory(
        p.join(tmp.path, 'net_fixtures', 'video'),
      );
      final Directory netBook = Directory(
        p.join(tmp.path, 'net_fixtures', 'book'),
      );
      final Directory netManga = Directory(
        p.join(tmp.path, 'net_fixtures', 'manga'),
      );
      _generateVideoFixture(netVideo, cfg);
      _generateBookFixture(netBook, cfg);
      _generateMangaFixture(netManga, cfg);

      final Map<String, String> mounts = <String, String>{
        'https://nas.local/webdav/video': netVideo.path,
        'https://nas.local/webdav/book': netBook.path,
        'https://nas.local/webdav/manga': netManga.path,
      };

      await _benchmarkSuite(
        suiteName: 'Network Video',
        kind: SourceLibraryKind.video,
        transport: 'webdav',
        rootPath: 'https://nas.local/webdav/video',
        remoteMounts: mounts,
        workDir: Directory(p.join(tmp.path, 'run_net_video')),
        cfg: cfg,
        mutateForIncremental: () => _mutateVideoFixture(netVideo),
      );
      await _benchmarkSuite(
        suiteName: 'Network Book',
        kind: SourceLibraryKind.book,
        transport: 'webdav',
        rootPath: 'https://nas.local/webdav/book',
        remoteMounts: mounts,
        workDir: Directory(p.join(tmp.path, 'run_net_book')),
        cfg: cfg,
        mutateForIncremental: () => _mutateBookFixture(netBook),
      );
      await _benchmarkSuite(
        suiteName: 'Network Manga',
        kind: SourceLibraryKind.manga,
        transport: 'webdav',
        rootPath: 'https://nas.local/webdav/manga',
        remoteMounts: mounts,
        workDir: Directory(p.join(tmp.path, 'run_net_manga')),
        cfg: cfg,
        mutateForIncremental: () => _mutateMangaFixture(netManga),
      );
    }
  } finally {
    enginePaths = const UninstalledEnginePaths();
    EpubStorage.debugBaseDirectoryOverride = null;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  }
}
