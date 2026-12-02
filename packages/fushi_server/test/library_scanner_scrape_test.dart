import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_ai_identity.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_ignored_works.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_pending_note.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_sweep_ledger.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_server/src/admin/admin_task_outcomes.dart';
import 'package:fushi_server/src/admin/admin_tasks.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_server/src/library_scanner.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:fushi_server/src/video_scrape_host.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'support/test_database_roots.dart';

/// 服务端扫描进来的视频要能被刮削（设计文档第 0 期：扫描器「视频经
/// `VideoBookRepository` upsert + ffmpeg 封面 + 刮削协调器」）。
///
/// 以前两处断链：① 扫描器写行不带 `sourceId`、也不把分集归成合集，刮削计划器
/// （只认「sourceId + 合集成员」）对服务端的库永远规划出零个作品；② 刮削协调器只在
/// 下载管线里建、且没有 torrent 后端时不建，扫描后从来没有人去刮。
void main() {
  late Directory tmp;
  late Directory libraryRoot;
  late FushiDatabase db;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_server_scrape_');
    libraryRoot = Directory(p.join(tmp.path, 'library'))..createSync();
    final ServerPaths paths = ServerPaths(p.join(tmp.path, 'data'));
    await paths.ensureLayout();
    enginePaths = paths;
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(
        setup: (db) => db.execute('PRAGMA foreign_keys = ON'),
      ),
    );
    await bindServerTestDatabaseRoots(db);
  });

  tearDown(() async {
    await db.close();
    enginePaths = const UninstalledEnginePaths();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  LibraryRootConfig root() => LibraryRootConfig(
    id: 'anime',
    path: libraryRoot.path,
    kind: SourceLibraryKind.video,
  );

  Future<ScanSummary> scan() => LibraryScanner(
    db: db,
    subtitleLanguage: 'ja',
  ).scanAll(<LibraryRootConfig>[root()]);

  void writeSeries(String series, int episodes) {
    final Directory dir = Directory(p.join(libraryRoot.path, series))
      ..createSync(recursive: true);
    for (int i = 1; i <= episodes; i++) {
      final String ep = i.toString().padLeft(2, '0');
      File(
        p.join(dir.path, '[Grp] $series - $ep [1080p].mkv'),
      ).writeAsStringSync('x');
    }
  }

  Future<SourceLibraryRow> onlySource() async {
    final List<SourceLibraryRow> sources = await db.getMediaSourcesByKind(
      'video',
    );
    expect(sources, hasLength(1));
    return sources.single;
  }

  test('视频根登记为本地来源，入库行带 sourceId，分集归成一部作品', () async {
    writeSeries('Frieren', 3);

    await scan();

    final SourceLibraryRow source = await onlySource();
    expect(source.transport, 'local');
    expect(
      p.equals(source.rootPath, p.normalize(libraryRoot.absolute.path)),
      isTrue,
    );
    expect(source.label, 'anime');
    final List<VideoBookRow> rows = await VideoBookRepository(db).listAll();
    expect(rows, hasLength(3));
    expect(rows.every((VideoBookRow r) => r.sourceId == source.id), isTrue);

    final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
      db,
    ).plan(source);
    expect(works, hasLength(1), reason: '三集应归成一部作品，而不是三个独立作品');
    expect(works.single.isEpisodic, isTrue);
    expect(works.single.members, hasLength(3));
  });

  test('重扫复用同一行来源，不重复登记', () async {
    writeSeries('Frieren', 2);
    await scan();
    await scan();

    await onlySource();
  });

  test('存量行（旧版本扫描进来、没有 sourceId）重扫时回填并归组', () async {
    writeSeries('Frieren', 2);
    // 模拟旧版本扫描的产物：只有行，没有来源、没有合集。
    final VideoBookRepository repo = VideoBookRepository(db);
    final Directory dir = Directory(p.join(libraryRoot.path, 'Frieren'));
    for (final FileSystemEntity f in dir.listSync()) {
      await repo.saveVideoBook(
        VideoBooksCompanion(
          bookUid: Value('legacy/${p.basename(f.path)}'),
          title: Value(p.basenameWithoutExtension(f.path)),
          videoPath: Value(rootRegistry.toStored(f.path)),
          importedAt: const Value(1),
        ),
      );
    }

    final ScanSummary summary = await scan();

    expect(summary.videosAdded, 0, reason: '存量行按路径去重，不重复入库');
    final SourceLibraryRow source = await onlySource();
    final List<VideoBookRow> rows = await repo.listAll();
    expect(rows.every((VideoBookRow r) => r.sourceId == source.id), isTrue);
    expect(await VideoSourceWorkPlanner(db).plan(source), hasLength(1));
  });

  group('扫描后补刮', () {
    late _RecordingProvider provider;
    late ServerConfig config;

    // 默认装机的形状：只有主源（AniDB），没有 TMDB key。[tmdb] 非 null = 这台主机
    // 配了 TMDB（调用方同时把 key 写进 [config]，补刮账本的指纹取自它）。
    Future<ServerVideoScrape> build({
      AiVideoIdentityAdvisor? advisor,
      VideoScrapeSweepLedger? ledger,
      _RecordingProvider? tmdb,
    }) async => ServerVideoScrape(
      db: db,
      prefs: await ServerPrefs.open(db),
      config: () => config,
      ledger: ledger ?? VideoScrapeSweepLedger(),
      coordinatorFactory: (scrapeConfig) => VideoSourceScrapeCoordinator(
        database: db,
        config: scrapeConfig,
        primaryProvider: VideoMetadataProviderKind.anidb,
        aiIdentityAdvisor: advisor,
        registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
          provider,
          ?tmdb,
        ]),
      ),
    );

    Future<String> onlyPendingId(ServerVideoScrape scrape) async =>
        (await scrape.pendingWorks()).single['id']! as String;

    setUp(() {
      provider = _RecordingProvider();
      config = ServerConfig.defaults(dataDir: p.join(tmp.path, 'data'));
    });

    test('扫描进来的作品交给刮削器（带作品标题问资料源）', () async {
      writeSeries('Frieren', 3);
      await scan();
      final ServerVideoScrape scrape = await build();
      addTearDown(scrape.close);

      await scrape.sweep();

      expect(provider.searchedTitles, isNotEmpty);
      expect(
        provider.searchedTitles.any((String t) => t.contains('Frieren')),
        isTrue,
        reason: '搜到的是作品名，不是某一集的文件名：${provider.searchedTitles}',
      );
      // 查无结果 → 留在待确认队列里（客户端可经互联手动指定）。
      expect(await scrape.pendingCount(), 1);
    });

    test('补刮结果里的 pending 是这一批跑完之后的数，不是发批次前算的那份', () async {
      writeSeries('Frieren', 3);
      await scan();
      final ServerVideoScrape scrape = await build();
      addTearDown(scrape.close);
      final String workKey = await onlyPendingId(scrape);
      // 批次进行中这部作品离开了待确认清单。真实场景是它被认出来；这里用「忽略」
      // 得到同样的清单变化，不依赖解析器的命中细节。
      provider.onSearch = () =>
          setVideoScrapeWorksIgnored(db, <String>[workKey], ignored: true);

      final VideoScrapeSweepRound round = await scrape.sweep();

      expect(round.status, VideoScrapeSweepStatus.completed);
      expect(provider.searchedTitles, isNotEmpty);
      expect(round.pendingAtPlan, hasLength(1), reason: '计划阶段还在清单里');
      final Map<String, Object?> result = await scrape.sweepRoundJson(round);
      expect(result['pending'], 0, reason: '结果里是跑完之后的数');
      expect(result['pending'], await scrape.pendingCount());
    });

    // 默认装机没有 TMDB key：主源查无就是查无，没配置的备用源不算出错。以前这里
    // 被记成「资料源不可用」（tmdb is not configured），一部都没认出来的补刮 / AI
    // 识别任务于是是 failed。
    test('默认装机（没配 TMDB）主源查无：干净跑完没认出来 → 补刮任务 succeeded；'
        'AI 识别有 AI 时是 not identified', () async {
      writeSeries('Frieren', 3);
      await scan();
      final ServerVideoScrape scrape = await build(advisor: _NoIdeaAdvisor());
      addTearDown(scrape.close);
      expect(scrape.scrapeConfig.tmdbApiKey, isEmpty);
      final String workKey = await onlyPendingId(scrape);

      final VideoScrapeSweepRound round = await scrape.sweep();
      final AdminTaskOutcome sweep = scrapeSweepTaskOutcome(
        round,
        result: await scrape.sweepRoundJson(round),
      );
      expect(round.report!.failedWorks, 1, reason: '协调器把查无也记成 failed');
      expect(sweep.succeeded, isTrue);
      expect(
        sweep.summary,
        'batch finished: 1 works, 0 identified, 1 not identified, 0 failed',
      );
      expect((sweep.result! as Map)['pending'], 1);
      expect(
        (await scrape.pendingWorks()).single['status'],
        VideoScrapePendingCause.notFound.name,
        reason: '待确认清单里的原因是查无，不是资料源不可用',
      );

      expect(scrape.aiIdentityAvailable, isTrue);
      final SourceScrapeReport report = await scrape.identifyPendingWithAi(
        workKey,
      );
      final AdminTaskOutcome identify = scrapeAiIdentifyTaskOutcome(
        report,
        aiAvailable: scrape.aiIdentityAvailable,
      );
      expect(identify.succeeded, isTrue);
      expect(identify.summary, 'not identified');
    });

    // 「查无」是当时那套配置下的结论。补刮账本按配置指纹作废（指纹含 TMDB key），
    // 所以后来配上 key，之前只有主源答过「查无」的作品不用等 7 天重试期。
    test('没配 TMDB 时记成查无的作品：配置不变重启不重刮；配上 TMDB key 后立刻重新尝试', () async {
      writeSeries('Frieren', 3);
      await scan();
      final File ledgerFile = File(p.join(tmp.path, 'sweep_ledger.json'));
      VideoScrapeSweepLedger ledger() =>
          VideoScrapeSweepLedger(file: ledgerFile);

      final ServerVideoScrape first = await build(ledger: ledger());
      await first.sweep();
      expect(
        (await first.pendingWorks()).single['status'],
        VideoScrapePendingCause.notFound.name,
      );
      first.close();
      final int askedOnce = provider.searchedTitles.length;
      expect(askedOnce, greaterThan(0));

      // 重启、配置没变：账本还认这次「试过没中」。
      final ServerVideoScrape unchanged = await build(ledger: ledger());
      await unchanged.sweep();
      unchanged.close();
      expect(provider.searchedTitles, hasLength(askedOnce));

      // 配上 TMDB key 再重启：指纹变了，旧结论作废，这一轮两个源都被问到。
      config = config.copyWith(tmdbApiKey: 'test-key');
      final _RecordingProvider tmdb = _RecordingProvider(
        kind: VideoMetadataProviderKind.tmdb,
      );
      final ServerVideoScrape withKey = await build(
        ledger: ledger(),
        tmdb: tmdb,
      );
      addTearDown(withKey.close);
      expect(withKey.scrapeConfig.tmdbApiKey, 'test-key');
      final VideoScrapeSweepRound round = await withKey.sweep();
      expect(round.status, VideoScrapeSweepStatus.completed);
      expect(provider.searchedTitles.length, greaterThan(askedOnce));
      expect(tmdb.searchedTitles, isNotEmpty);
    });

    test('这台主机没有装配 AI：AI 识别没认出来 → failed（AI 没被问到）', () async {
      writeSeries('Frieren', 3);
      await scan();
      final ServerVideoScrape scrape = await build();
      addTearDown(scrape.close);

      expect(scrape.aiIdentityAvailable, isFalse);
      final AdminTaskOutcome identify = scrapeAiIdentifyTaskOutcome(
        await scrape.identifyPendingWithAi(await onlyPendingId(scrape)),
        aiAvailable: scrape.aiIdentityAvailable,
      );
      expect(identify.succeeded, isFalse);
      expect(identify.summary, contains('AI identification is not configured'));
    });

    test('资料源出错：协调器只把错记进报告、不抛 → 补刮任务与 AI 识别任务都是 failed', () async {
      writeSeries('Frieren', 3);
      await scan();
      final ServerVideoScrape scrape = await build(advisor: _NoIdeaAdvisor());
      addTearDown(scrape.close);
      final String workKey = await onlyPendingId(scrape);
      provider.failure = StateError('provider exploded');

      final VideoScrapeSweepRound round = await scrape.sweep();
      expect(
        round.status,
        VideoScrapeSweepStatus.completed,
        reason: '批次本身正常返回，错只在报告里',
      );
      expect(round.report!.succeededWorks, 0);
      expect(round.report!.faultedWorks, 1);
      final AdminTaskOutcome sweep = scrapeSweepTaskOutcome(
        round,
        result: await scrape.sweepRoundJson(round),
      );
      expect(sweep.succeeded, isFalse);
      expect(sweep.summary, startsWith('failed: 1 error: '));

      final AdminTaskOutcome identify = scrapeAiIdentifyTaskOutcome(
        await scrape.identifyPendingWithAi(workKey),
        aiAvailable: scrape.aiIdentityAvailable,
      );
      expect(identify.succeeded, isFalse);
      expect(identify.summary, startsWith('failed: 1 error: '));
      expect((identify.result! as Map)['faultedWorks'], 1);
    });

    test('scan_scrape: false → 不发任何资料源请求', () async {
      writeSeries('Frieren', 2);
      await scan();
      config = config.copyWith(scanScrape: false);
      final ServerVideoScrape scrape = await build();
      addTearDown(scrape.close);

      await scrape.sweep();

      expect(provider.searchedTitles, isEmpty);
      expect(scrape.status()['enabled'], isFalse);
    });

    test('TMDB key：配置文件优先，其次偏好表；都没有就是空（服务端没有内置 key）', () async {
      final ServerPrefs prefs = await ServerPrefs.open(db);
      expect(resolveServerTmdbApiKey(config, prefs), isEmpty);
      await prefs.setPref('video_scraper_tmdb_api_key', 'from-prefs');
      expect(resolveServerTmdbApiKey(config, prefs), 'from-prefs');
      expect(
        resolveServerTmdbApiKey(
          config.copyWith(tmdbApiKey: ' from-yaml '),
          prefs,
        ),
        'from-yaml',
      );
    });
  });

  test('配置往返：scan_scrape / tmdb_api_key', () {
    final ServerConfig written = ServerConfig.defaults(
      dataDir: p.join(tmp.path, 'data'),
    ).copyWith(scanScrape: false, tmdbApiKey: 'k123');
    final ServerConfig read = ServerConfig.parse(
      written.toYaml(),
      configDir: tmp.path,
    );
    expect(read.scanScrape, isFalse);
    expect(read.tmdbApiKey, 'k123');
    final ServerConfig defaults = ServerConfig.parse('', configDir: tmp.path);
    expect(defaults.scanScrape, isTrue);
    expect(defaults.tmdbApiKey, isNull);
  });
}

/// 配好了、但对什么都给不出搜索词也不选候选的 AI。
class _NoIdeaAdvisor implements AiVideoIdentityAdvisor {
  @override
  String? get capabilityKey => 'test:no-idea';

  @override
  Future<AiVideoIdentityDecision> decide(AiVideoIdentityQuery query) async =>
      const AiVideoIdentityDecision(key: null, confidence: 0);

  @override
  Future<List<String>> suggestSearchTitles(AiVideoIdentityQuery query) async =>
      const <String>[];
}

/// 只记录被问了什么标题的资料源：查无结果，不依赖解析器的命中细节。
class _RecordingProvider implements VideoMetadataProvider {
  _RecordingProvider({this.kind = VideoMetadataProviderKind.anidb});

  final VideoMetadataProviderKind kind;

  final List<String> searchedTitles = <String>[];

  /// 非 null = 每次搜索都抛它。
  Error? failure;

  /// 每次搜索时先跑一遍（模拟批次进行中库状态变了）。
  Future<void> Function()? onSearch;

  @override
  VideoMetadataProviderKind get providerKind => kind;

  @override
  bool get isAvailable => true;

  @override
  Future<List<VideoMetadataWork>> search(
    VideoMetadataSearchRequest request,
  ) async {
    searchedTitles.add(request.title);
    await onSearch?.call();
    if (failure case final Error error) throw error;
    return const <VideoMetadataWork>[];
  }

  @override
  Future<VideoMetadataWork?> fetchWork(VideoMetadataLookup lookup) async =>
      null;

  @override
  Future<List<VideoMetadataSeason>> fetchSeasons(
    VideoMetadataLookup lookup,
  ) async => const <VideoMetadataSeason>[];

  @override
  Future<List<VideoMetadataEpisode>> fetchEpisodes(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
  }) async => const <VideoMetadataEpisode>[];

  @override
  void close() {}
}
