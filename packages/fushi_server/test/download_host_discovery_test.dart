import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart'
    show pdfiumInitializer;
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/video/download/video_subtitle_registry.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_sweep_ledger.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/sync/downloads/host_download_host.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/discovery_import_host.dart';
import 'package:fushi_server/src/download_host.dart';
import 'package:fushi_server/src/server_identity.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_pdfium.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:fushi_server/src/video_scrape_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'minimal_pdf.dart';

/// 服务端代下载的非视频域：能力位 `kinds` 与真实能执行的一致；小说从入队、
/// 「下载」（假后端报完成、文件就在磁盘上）到落进服务端书库一条龙；接不了的
/// 域 400、接不了的文件（PDF）以稳定原因码挡下而不是假装导入了。
void main() {
  late Directory tmp;
  late FushiDatabase db;
  late Directory saveRoot;
  late _CompletedTorrentBackend backend;
  late ServerDownloadHost host;

  const String hash = '0123456789abcdef0123456789abcdef01234567';
  const String magnet = 'magnet:?xt=urn:btih:$hash&dn=novel';

  Future<ServerDownloadHost> build(
    List<(String, List<int>)> files, {
    VideoSubtitleRegistry Function()? subtitleRegistryFactory,
  }) async {
    saveRoot = Directory(p.join(tmp.path, 'torrent_save'))
      ..createSync(recursive: true);
    final List<TorrentFileEntry> entries = <TorrentFileEntry>[];
    for (int i = 0; i < files.length; i++) {
      final (String rel, List<int> bytes) = files[i];
      File(p.join(saveRoot.path, rel))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes);
      entries.add(
        TorrentFileEntry(name: rel, size: bytes.length, progress: 1, index: i),
      );
    }
    backend = _CompletedTorrentBackend(
      snapshot: TorrentSnapshot(
        hash: hash,
        name: 'Pack',
        progress: 1,
        phase: TorrentPhase.seeding,
        rawState: 'uploading',
        savePath: saveRoot.path,
        contentPath: p.join(saveRoot.path, p.split(files.first.$1).first),
        amountLeft: 0,
      ),
      files: entries,
    );
    final ServerConfig config = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    );
    final ServerPaths paths = ServerPaths(config.dataDir);
    await paths.ensureLayout();
    final ServerPrefs prefs = await ServerPrefs.open(db);
    final ServerDownloadHost built = ServerDownloadHost(
      config: config,
      paths: paths,
      db: db,
      prefs: prefs,
      identity: await ServerIdentity.loadOrCreate(prefs),
      scrape: ServerVideoScrape(
        db: db,
        prefs: prefs,
        config: () => config,
        ledger: VideoScrapeSweepLedger(),
        coordinatorFactory: (scrapeConfig) => VideoSourceScrapeCoordinator(
          database: db,
          config: scrapeConfig,
          registry: VideoMetadataProviderRegistry(
            const <VideoMetadataProvider>[],
          ),
        ),
      ),
      backendOverride: backend,
      pollInterval: const Duration(milliseconds: 20),
      // 默认不装任何字幕来源：测试不联网。
      subtitleRegistryFactory:
          subtitleRegistryFactory ??
          () => VideoSubtitleRegistry(const <VideoSubtitleProvider>[]),
    );
    await built.start();
    return built;
  }

  Future<VideoDownloadJobRow> waitFor(
    String jobId,
    bool Function(VideoDownloadJobRow row) done,
  ) async {
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 20));
    while (DateTime.now().isBefore(deadline)) {
      final VideoDownloadJobRow? row = await db.getVideoDownloadJob(jobId);
      if (row != null && done(row)) return row;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    throw TimeoutException(
      'job $jobId stuck: ${await db.getVideoDownloadJob(jobId)}',
    );
  }

  bool settled(VideoDownloadJobRow row) =>
      row.lifecycle == VideoDownloadJobLifecycle.completed ||
      row.lifecycle == VideoDownloadJobLifecycle.failed ||
      row.lifecycle == VideoDownloadJobLifecycle.needsAttention;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_server_dl_kinds_');
    enginePaths = ServerPaths(p.join(tmp.path, 'data'));
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    // 与服务端装配同一个 PDFium 钩子（serverEngineHostBindings 的 pdfium 槽位）。
    pdfiumInitializer = initServerPdfium;
  });

  tearDown(() async {
    await host.stop();
    await db.close();
    enginePaths = const UninstalledEnginePaths();
    pdfiumInitializer = null;
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  test('能力位 kinds = video + 服务端真能入库的域；game 投了 400（ArgumentError）', () async {
    host = await build(<(String, List<int>)>[
      ('Novel/book.txt', 'x'.codeUnits),
    ]);
    final Map<String, Object?> cap = await host.capability();
    expect(cap['supported'], isTrue);
    expect(cap['kinds'], <String>['video', 'novel', 'manga', 'audiobook']);
    // 宣告的非视频域必须是协议里的合法值，且不含游戏。
    expect(
      kHostDownloadDiscoveryKinds.containsAll(kServerDownloadDiscoveryKinds),
      isTrue,
    );
    expect(kServerDownloadDiscoveryKinds, isNot(contains('game')));
    await expectLater(
      host.add(
        HostDownloadAddRequest.magnet(
          magnetUri: magnet,
          title: 'Game',
          discoveryKind: 'game',
        ),
      ),
      throwsA(isA<ArgumentError>()),
    );
    await expectLater(
      host.add(
        HostDownloadAddRequest.magnet(
          magnetUri: magnet,
          title: 'X',
          discoveryKind: 'nonsense',
        ),
      ),
      throwsA(isA<ArgumentError>()),
    );
    expect(await db.getVideoDownloadJobs(), isEmpty, reason: '被拒的域不能留下任务行');
  });

  test('字幕来源不随管线起停：每次用时按当前偏好现建、用完即关；重载索引器不碰它；一家没配时为空', () async {
    final List<_ClosingSubtitleProvider> built = <_ClosingSubtitleProvider>[];
    host = await build(
      <(String, List<int>)>[('Novel/book.txt', 'x'.codeUnits)],
      subtitleRegistryFactory: () {
        final _ClosingSubtitleProvider provider = _ClosingSubtitleProvider();
        built.add(provider);
        return VideoSubtitleRegistry(<VideoSubtitleProvider>[provider]);
      },
    );
    final int afterStart = built.length;
    expect(
      built.every((_ClosingSubtitleProvider p) => p.closed),
      isTrue,
      reason: '启动日志查过一次来源，查完即关，管线不常驻持有',
    );

    expect(host.subtitleProviderIds, <String>['fake-subs']);
    expect(built, hasLength(afterStart + 1), reason: '每次查都按当前偏好现建');
    expect(built.last.closed, isTrue);

    await host.reloadResourceIndexers();
    expect(built, hasLength(afterStart + 1), reason: '重建管线不再预建字幕来源');

    await host.stop();
    host = await build(<(String, List<int>)>[
      ('Novel/book.txt', 'x'.codeUnits),
    ]);
    expect(host.subtitleProviderIds, isEmpty);
  });

  test('小说（txt）：入队 → 下载完成 → 转 EPUB 落进服务端书库', () async {
    host = await build(<(String, List<int>)>[
      (
        'Novel/吾輩は猫である.txt',
        utf8.encode('吾輩は猫である。名前はまだ無い。\n\nどこで生れたかとんと見当がつかぬ。\n'),
      ),
    ]);

    final String jobId = await host.add(
      HostDownloadAddRequest.magnet(
        magnetUri: magnet,
        title: '吾輩は猫である',
        discoveryKind: 'novel',
      ),
    );
    final VideoDownloadJobRow row = await waitFor(jobId, settled);
    expect(
      row.lifecycle,
      VideoDownloadJobLifecycle.completed,
      reason: '${row.lastError}',
    );
    expect(row.organizationPolicy, 'discovery-novel');
    expect(row.targetSourceId, isNull, reason: '非视频任务不进受管视频来源');
    expect(backend.addCalls, 1);
    final List<EpubBookRow> books = await db.getAllEpubBooks();
    expect(books, hasLength(1));
    expect(books.single.title, '吾輩は猫である');
  });

  test('BUG-3437：deleteJob 显式 deleteFiles 按字面执行；缺省（旧客户端）保持连文件一起删', () async {
    host = await build(<(String, List<int>)>[
      ('Novel/book.txt', 'x'.codeUnits),
    ]);
    Future<File> seed(String jobId) async {
      final int now = DateTime.now().millisecondsSinceEpoch;
      final File file = File(p.join(tmp.path, '$jobId.mkv'))
        ..writeAsStringSync('payload');
      await db.upsertVideoDownloadJob(
        VideoDownloadJobsCompanion.insert(
          jobId: jobId,
          resourceProvider: 'nyaa:test',
          selectedResourceId: 'r1',
          mediaKind: 'tv',
          title: 'Frieren',
          backendKind: 'embedded',
          fingerprint: 'fp',
          lifecycle: const Value<String>(VideoDownloadJobLifecycle.completed),
          stage: const Value<String>(VideoDownloadJobStage.import),
          createdAt: now,
          updatedAt: now,
        ),
      );
      await db.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: jobId,
          backendFileIndex: const Value<int?>(0),
          originalRelativePath: p.basename(file.path),
          currentRelativePath: p.basename(file.path),
          finalAbsolutePath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(file.path),
          ),
          kind: const Value<String>('video'),
          status: const Value<String>(VideoDownloadJobFileStatus.imported),
          createdAt: now,
          updatedAt: now,
        ),
      );
      return file;
    }

    final File kept = await seed('job-keep');
    await host.deleteJob('job-keep', deleteFiles: false);
    expect(await db.getVideoDownloadJob('job-keep'), isNull);
    expect(kept.existsSync(), isTrue, reason: '对端没勾「同时删除文件」就不能删');

    final File dropped = await seed('job-drop');
    await host.deleteJob('job-drop', deleteFiles: true);
    expect(dropped.existsSync(), isFalse);

    final File legacy = await seed('job-legacy');
    await host.deleteJob('job-legacy');
    expect(await db.getVideoDownloadJob('job-legacy'), isNull);
    expect(legacy.existsSync(), isFalse, reason: '旧客户端不带参数：服务端历史缺省连数据一起删');
  });

  test(
    '小说包里的坏 PDF：引擎 PdfImporter 打不开，落终态 documentUnreadable、不退避重试、书库不动',
    () async {
      host = await build(<(String, List<int>)>[
        ('Novel/scan.pdf', '%PDF-1.4\n'.codeUnits),
      ]);
      final String jobId = await host.add(
        HostDownloadAddRequest.magnet(
          magnetUri: magnet,
          title: 'scan',
          discoveryKind: 'novel',
        ),
      );
      final VideoDownloadJobRow row = await waitFor(jobId, settled);
      expect(row.lifecycle, isNot(VideoDownloadJobLifecycle.completed));
      expect(row.lastError, contains('documentUnreadable'));
      expect(row.attemptCount, lessThanOrEqualTo(1), reason: '内容问题不该按可重试错误退避');
      expect(await db.getAllEpubBooks(), isEmpty);
    },
  );

  test('小说包里的真 PDF：服务端经随包 PDFium 入库（format=pdf）', () async {
    host = await build(<(String, List<int>)>[
      ('Novel/scan.pdf', minimalOnePagePdf()),
    ]);
    final String jobId = await host.add(
      HostDownloadAddRequest.magnet(
        magnetUri: magnet,
        title: 'scan',
        discoveryKind: 'novel',
      ),
    );
    final VideoDownloadJobRow row = await waitFor(jobId, settled);
    expect(
      row.lifecycle,
      VideoDownloadJobLifecycle.completed,
      reason: '${row.lastError}',
    );
    final List<EpubBookRow> books = await db.getAllEpubBooks();
    expect(books, hasLength(1));
    expect(books.single.format, BookFormat.pdf.dbValue);
    expect(books.single.chapterCount, 1);
  });

  test('宿主 PDFium 加载失败：落终态 unsupportedOnThisHost，不白白重试', () async {
    pdfiumInitializer = () async =>
        throw ArgumentError('Failed to load dynamic library pdfium');
    host = await build(<(String, List<int>)>[
      ('Novel/scan.pdf', minimalOnePagePdf()),
    ]);
    final String jobId = await host.add(
      HostDownloadAddRequest.magnet(
        magnetUri: magnet,
        title: 'scan',
        discoveryKind: 'novel',
      ),
    );
    final VideoDownloadJobRow row = await waitFor(jobId, settled);
    expect(row.lastError, contains('unsupportedOnThisHost'));
    expect(row.attemptCount, lessThanOrEqualTo(1));
    expect(await db.getAllEpubBooks(), isEmpty);
  });
}

/// 永远「已下载完成」的假后端：文件已经在 [TorrentSnapshot.savePath] 下。
class _CompletedTorrentBackend
    with TorrentBackendWithoutOptionalOps
    implements TorrentBackend {
  _CompletedTorrentBackend({required this.snapshot, required this.files});

  final TorrentSnapshot snapshot;
  final List<TorrentFileEntry> files;
  int addCalls = 0;

  @override
  Future<bool> addTorrent(
    String magnetOrUrl, {
    required String category,
    String? savePath,
    bool sequential = false,
    bool firstLastPiecePrio = false,
  }) async {
    addCalls += 1;
    return true;
  }

  @override
  Future<List<TorrentSnapshot>> listTorrents({
    String? category,
    Set<String>? hashes,
  }) async =>
      addCalls == 0 ? const <TorrentSnapshot>[] : <TorrentSnapshot>[snapshot];

  @override
  Future<List<TorrentFileEntry>> listFiles(String torrentId) async => files;

  @override
  Future<bool> prepareCategory(String category) async => true;

  @override
  Future<TorrentProbeOutcome> probeConnection() async =>
      const TorrentProbeOutcome.ok('fake');

  @override
  Future<TorrentStorageResult> renameFile(
    String torrentId,
    int fileIndex,
    String newPath,
  ) async => TorrentStorageResult(ok: true, path: newPath);

  @override
  Future<TorrentStorageResult> moveStorage(
    String torrentId,
    String newSavePath,
  ) async => TorrentStorageResult(ok: true, path: newSavePath);

  @override
  void close() {}
}

/// 只记关闭的假字幕来源（测 registry 生命周期，不搜不下）。
class _ClosingSubtitleProvider implements VideoSubtitleProvider {
  bool closed = false;

  @override
  String get id => 'fake-subs';

  @override
  int get priority => 100;

  @override
  bool get allowsFreeProbeDownload => false;

  @override
  Future<ProviderBatchResult<VideoSubtitleCandidate>> search(
    VideoSubtitleSearchRequest request,
  ) async => ProviderBatchResult<VideoSubtitleCandidate>.success(
    const <VideoSubtitleCandidate>[],
  );

  @override
  Future<VideoSubtitleDownload> download(VideoSubtitleCandidate candidate) =>
      throw UnimplementedError();

  @override
  void close() => closed = true;
}
