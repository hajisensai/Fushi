import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_ignored_works.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_pending_note.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_scope.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_sweep_ledger.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart';

/// 这些用例的视频路径都是虚构的（`D:/A/...`）：存在性判据一律当「在」，
/// BUG-4055 的「文件都不在就不进清单」由专门的用例注入真判据来测。
Future<bool> _allMembersPresent(String _) async => true;

/// BUG-2000：库内自动补刮只认「从未刮出规范身份」这一条判据，批次 scope 记
/// 'sweep'；BUG-2001：集号标签型标题进待确认队列但不做自动尝试。
class _RecordingRunner implements VideoSourceScrapeRunner {
  final List<int> sourceIds = <int>[];
  final List<List<String>> plannedTitles = <List<String>>[];
  final List<String> runScopes = <String>[];

  /// true = 每部作品都因资料源临时不可用（504）而失败。
  bool transientFailure = false;

  /// 非 null = 每部作品都留在待确认，并在 warnings 里带一条 [aiWarning]
  /// 消息（`ai:failed …`）；[aiWarningTransient] 决定它是否标成临时不可用。
  String? aiWarning;
  bool aiWarningTransient = true;

  @override
  Future<SourceScrapeReport> scrapeSource(
    SourceLibraryRow source, {
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
    VideoSourceScrapeConfirmationCallback? onConfirmation,
    VideoSourceScrapeBatchContext? batchContext,
    List<VideoSourceScrapeWork>? plannedWorks,
    String runScope = 'source',
  }) async {
    sourceIds.add(source.id);
    plannedTitles.add(<String>[
      for (final VideoSourceScrapeWork work
          in plannedWorks ?? const <VideoSourceScrapeWork>[])
        work.title,
    ]);
    runScopes.add(runScope);
    if (transientFailure) {
      final List<VideoSourceScrapeWork> works =
          plannedWorks ?? const <VideoSourceScrapeWork>[];
      return SourceScrapeReport(
        sourceIds: <int>[source.id],
        totalWorks: works.length,
        failedWorks: works.length,
        errors: <SourceScrapeIssue>[
          for (final VideoSourceScrapeWork work in works)
            SourceScrapeIssue(
              workTitle: work.title,
              message: 'MAL anime/1/full HTTP 504',
              providerUnavailable: true,
              workKey: work.stableKey,
            ),
        ],
      );
    }
    final String? warning = aiWarning;
    if (warning != null) {
      final List<VideoSourceScrapeWork> works =
          plannedWorks ?? const <VideoSourceScrapeWork>[];
      return SourceScrapeReport(
        sourceIds: <int>[source.id],
        totalWorks: works.length,
        pendingConfirmations: works.length,
        warnings: <SourceScrapeIssue>[
          for (final VideoSourceScrapeWork work in works)
            SourceScrapeIssue(
              workTitle: work.title,
              message: warning,
              providerUnavailable: aiWarningTransient,
              workKey: work.stableKey,
            ),
        ],
      );
    }
    return SourceScrapeReport(
      sourceIds: <int>[source.id],
      totalWorks: plannedWorks?.length ?? 0,
      succeededWorks: plannedWorks?.length ?? 0,
    );
  }
}

class _BlockingRunner implements VideoSourceScrapeRunner {
  final Completer<void> release = Completer<void>();
  final List<List<String>> plannedTitles = <List<String>>[];

  @override
  Future<SourceScrapeReport> scrapeSource(
    SourceLibraryRow source, {
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
    VideoSourceScrapeConfirmationCallback? onConfirmation,
    VideoSourceScrapeBatchContext? batchContext,
    List<VideoSourceScrapeWork>? plannedWorks,
    String runScope = 'source',
  }) async {
    plannedTitles.add(<String>[
      for (final VideoSourceScrapeWork work
          in plannedWorks ?? const <VideoSourceScrapeWork>[])
        work.title,
    ]);
    await release.future;
    return SourceScrapeReport(sourceIds: <int>[source.id]);
  }
}

/// 批次直接抛错的 runner（协调器之外的失败：互斥门 / 数据库 / 断言）。
class _ThrowingRunner implements VideoSourceScrapeRunner {
  @override
  Future<SourceScrapeReport> scrapeSource(
    SourceLibraryRow source, {
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
    VideoSourceScrapeConfirmationCallback? onConfirmation,
    VideoSourceScrapeBatchContext? batchContext,
    List<VideoSourceScrapeWork>? plannedWorks,
    String runScope = 'source',
  }) async => throw StateError('batch exploded');
}

class _RecordingEngineLog implements EngineLogSink {
  final List<String> sources = <String>[];

  @override
  void log(String source, Object error, [StackTrace? stack]) =>
      sources.add(source);

  @override
  void logDiagnostic(String source, Object info) {}

  @override
  void logFatal(String source, Object error, [StackTrace? stack]) =>
      sources.add(source);
}

/// 按表名数查询次数（video-36j：一轮计划里整表各读一次，与来源数无关）。
class _SelectCounter extends QueryInterceptor {
  final List<String> selects = <String>[];

  /// 主 FROM 是 [table] 的语句数（子查询里的 FROM 不算：快照按库内视频收窄合集
  /// 时子查询会引用 video_books / media_collection_items，那不是又读了一遍整表）。
  int countFrom(String table) => selects
      .where(
        (String sql) => RegExp(
          '^SELECT .*? FROM "?$table"?(?![a-z_])',
        ).hasMatch(_withoutSubqueries(sql)),
      )
      .length;

  static String _withoutSubqueries(String sql) {
    final RegExp innermost = RegExp(r'\(\s*SELECT[^()]*\)');
    String out = sql;
    while (innermost.hasMatch(out)) {
      out = out.replaceAll(innermost, '_SUBQUERY_');
    }
    return out;
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    selects.add(statement);
    return super.runSelect(executor, statement, args);
  }
}

void main() {
  late FushiDatabase db;
  late _RecordingRunner runner;
  late VideoSourceScrapeTaskController controller;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    runner = _RecordingRunner();
    controller = VideoSourceScrapeTaskController(runner);
  });

  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Future<int> addSource(String root) => db.insertMediaSource(
    MediaSourcesCompanion.insert(
      label: root,
      mediaKind: 'video',
      rootPath: root,
      createdAt: 1,
    ),
  );

  Future<void> addVideo(
    String uid,
    String path,
    int sourceId, {
    String? title,
  }) => db.upsertVideoBook(
    VideoBooksCompanion(
      bookUid: Value<String>(uid),
      title: Value<String>(title ?? uid),
      videoPath: Value<StoredPath?>(rootRegistry.toStored(path)),
      sourceId: Value<int?>(sourceId),
    ),
  );

  /// 「导入文件夹（仅此一次）」的临时来源行（configJson 带 oneShot 标记）。
  Future<int> addOneShotSource(String root) => db.insertMediaSource(
    MediaSourcesCompanion.insert(
      label: root,
      mediaKind: 'video',
      rootPath: root,
      createdAt: 1,
      configJson: Value<String?>(
        encodeSourceConfig(<String, Object?>{kSourceConfigOneShotKey: true}),
      ),
    ),
  );

  /// 没有来源的视频（手动导入 / 临时行删掉后）。
  Future<void> addLooseVideo(
    String uid,
    String path, {
    String? title,
    String? groupingMode,
  }) => db.upsertVideoBook(
    VideoBooksCompanion(
      bookUid: Value<String>(uid),
      title: Value<String>(title ?? uid),
      videoPath: Value<StoredPath?>(rootRegistry.toStored(path)),
      videoGroupingMode: Value<String?>(groupingMode),
    ),
  );

  /// 给某本书种上规范作品行 + 一条作品级身份（= 已刮削）。[tmdbId] 给了就再种
  /// 一条 TMDB 身份并把作品记成电视剧（刷新探针只看 tv + tmdb）。
  Future<void> seedIdentityForBook(
    String bookUid, {
    int? tmdbId,
    int? updatedAt,
  }) async {
    final int workId = await db
        .into(db.videoMetadataWorks)
        .insert(
          VideoMetadataWorksCompanion.insert(
            bookUid: Value<String?>(bookUid),
            mediaType: tmdbId == null ? 'movie' : 'tv',
            title: 'seeded',
            // 刚刮过：不落进「过期重刷」（那是下面刷新组专门测的）。
            updatedAt: updatedAt ?? DateTime.now().millisecondsSinceEpoch,
          ),
        );
    await db
        .into(db.videoMetadataProviderIdentities)
        .insert(
          VideoMetadataProviderIdentitiesCompanion.insert(
            identityKey: 'work:$workId:anidb',
            workId: Value<int?>(workId),
            provider: 'anidb',
            externalId: '123',
            updatedAt: 1,
          ),
        );
    if (tmdbId != null) {
      await db
          .into(db.videoMetadataProviderIdentities)
          .insert(
            VideoMetadataProviderIdentitiesCompanion.insert(
              identityKey: 'work:$workId:tmdb',
              workId: Value<int?>(workId),
              provider: 'tmdb',
              externalId: '$tmdbId',
              isPrimary: const Value<bool>(true),
              updatedAt: 1,
            ),
          );
    }
  }

  VideoLibraryScrapeSweep sweep({
    bool Function()? isEnabled,
    bool Function()? isHashReady,
    String? Function()? aiCapabilityKey,
  }) => VideoLibraryScrapeSweep(
    database: db,
    memberExists: _allMembersPresent,
    controller: controller,
    isEnabled: isEnabled,
    isHashReady: isHashReady,
    aiCapabilityKey: aiCapabilityKey,
  );

  test('只补刮无规范身份的作品，批次 scope 记 sweep', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      title: 'Unscraped Movie',
    );
    await addVideo(
      'movie-b',
      'D:/A/Scraped Movie (2021).mkv',
      sourceId,
      title: 'Scraped Movie',
    );
    await seedIdentityForBook('movie-b');

    await sweep().sweepRound();

    expect(runner.sourceIds, <int>[sourceId]);
    expect(runner.plannedTitles.single, <String>['Unscraped Movie']);
    expect(runner.runScopes.single, 'sweep');
  });

  // BUG-4055：库外删掉的视频行仍在库里（#792 有意保留暂缺文件的进度与资料），
  // 但文件都不在的作品不得进待确认队列、不得被自动补刮 / 刷新；文件回来后自然
  // 回到队列。用真实磁盘与默认判据，不注入存在性。
  test('成员文件都不在磁盘上的作品不进待确认队列、不自动补刮，文件回来后复现', () async {
    final Directory root = Directory.systemTemp.createTempSync('bug4055_');
    addTearDown(() => root.deleteSync(recursive: true));
    final String present = '${root.path}/Present Movie (2020).mkv';
    final String deleted = '${root.path}/Deleted Movie (2021).mkv';
    File(present).writeAsBytesSync(<int>[0]);
    final int sourceId = await addSource(root.path);
    await addVideo('movie-a', present, sourceId, title: 'Present Movie');
    await addVideo('movie-b', deleted, sourceId, title: 'Deleted Movie');
    final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
      database: db,
      controller: controller,
    );

    expect(
      (await service.pendingWorks()).map(
        (VideoPendingScrapeWork e) => e.work.title,
      ),
      <String>['Present Movie'],
      reason: '已删除文件的作品不得留在待确认队列',
    );
    expect(
      await db.getVideoBookByBookUid('movie-b'),
      isNotNull,
      reason: '行与进度原样保留（#792 语义不变）',
    );

    await service.sweepRound();
    expect(runner.plannedTitles.single, <String>['Present Movie']);

    File(deleted).writeAsBytesSync(<int>[0]);
    expect(
      (await service.pendingWorks()).map(
        (VideoPendingScrapeWork e) => e.work.title,
      ),
      unorderedEquals(<String>['Present Movie', 'Deleted Movie']),
      reason: '文件回来（重新插盘 / 网络盘上线）后作品回到队列',
    );
  });

  test('合集只要还有一个成员文件在就照常进队列；全不在才跳过', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo('e1', 'D:/A/Show/Show S01E01.mkv', sourceId, title: 'E1');
    await addVideo('e2', 'D:/A/Show/Show S01E02.mkv', sourceId, title: 'E2');
    final int collectionId = await db.createMediaCollection(
      'Show',
      collectionType: 'playlist',
    );
    await db.addToCollection(collectionId, MediaKind.video, 'e1');
    await db.addToCollection(collectionId, MediaKind.video, 'e2');
    // 判在不在盘上的是成员逻辑路径在本机解析出的路径（与生产 `File(...).exists()` 同一入参）。
    String onHost(String path) =>
        rootRegistry.localPathOrEmpty(rootRegistry.toStored(path));
    Set<String> onDisk = <String>{onHost('D:/A/Show/Show S01E02.mkv')};
    VideoLibraryScrapeSweep service() => VideoLibraryScrapeSweep(
      database: db,
      controller: controller,
      memberExists: (String path) async => onDisk.contains(path),
    );

    expect(
      (await service().pendingWorks()).map(
        (VideoPendingScrapeWork e) => e.work.title,
      ),
      <String>['Show'],
      reason: '只删了 E01：作品还在，照常待确认',
    );
    onDisk = <String>{};
    expect(await service().pendingWorks(), isEmpty, reason: '整部都删了才跳过');
  });

  // BUG-2828：待确认清单要能说出「为什么还没认出来」——取最近一次运行记录里
  // 这部作品的挂起原因；没刮过的作品不编造原因。
  test('待确认作品带上最近一次运行记录里的挂起原因', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      title: 'Unscraped Movie',
    );
    await addVideo(
      'movie-b',
      'D:/A/Other Movie (2021).mkv',
      sourceId,
      title: 'Other Movie',
    );
    final VideoLibraryScrapeSweep service = sweep();
    final List<VideoPendingScrapeWork> planned = await service.pendingWorks();
    final String keyA = planned
        .singleWhere(
          (VideoPendingScrapeWork e) => e.work.title == 'Unscraped Movie',
        )
        .work
        .stableKey;
    String note(VideoScrapePendingCause cause, VideoScrapeAiOutcome ai) =>
        encodeVideoScrapePendingNote(
          VideoScrapePendingNote(
            cause: cause,
            aiOutcome: ai,
            candidateCount: 3,
            workKeys: <String>[keyA],
            reason: 'r',
          ),
        );
    Future<void> addRun(int startedAt, String message) => db
        .into(db.videoSourceScrapeRuns)
        .insert(
          VideoSourceScrapeRunsCompanion.insert(
            sourceId: Value<int?>(sourceId),
            scope: 'sweep',
            status: 'completed',
            startedAt: startedAt,
            updatedAt: startedAt,
            pendingConfirmations: const Value<int>(1),
            summaryJson: Value<String?>(
              encodeSourceScrapeReport(
                SourceScrapeReport(
                  sourceIds: <int>[sourceId],
                  warnings: <SourceScrapeIssue>[
                    SourceScrapeIssue(
                      workTitle: 'Unscraped Movie',
                      message: message,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
    await addRun(
      1,
      note(VideoScrapePendingCause.notFound, VideoScrapeAiOutcome.notAsked),
    );
    await addRun(
      2,
      note(
        VideoScrapePendingCause.awaitingConfirmation,
        VideoScrapeAiOutcome.unassigned,
      ),
    );
    // 之后逐个导入的单作品刮削都成功了：它们不带挂起标记，也不能把上面那条
    // 原因挤出回看窗口。
    for (int i = 0; i < 25; i++) {
      await db
          .into(db.videoSourceScrapeRuns)
          .insert(
            VideoSourceScrapeRunsCompanion.insert(
              sourceId: Value<int?>(sourceId),
              scope: 'single',
              status: 'completed',
              startedAt: 100 + i,
              updatedAt: 100 + i,
            ),
          );
    }

    final List<VideoPendingScrapeWork> pending = await service
        .pendingWorksWithReasons();
    final VideoScrapePendingNote? a = pending
        .singleWhere(
          (VideoPendingScrapeWork e) => e.work.title == 'Unscraped Movie',
        )
        .pendingNote;
    expect(
      a?.cause,
      VideoScrapePendingCause.awaitingConfirmation,
      reason: '取最近一次运行的原因',
    );
    expect(a?.aiOutcome, VideoScrapeAiOutcome.unassigned);
    expect(
      pending
          .singleWhere(
            (VideoPendingScrapeWork e) => e.work.title == 'Other Movie',
          )
          .pendingNote,
      isNull,
    );
  });

  test('集号标签型标题进待确认队列但不自动补刮', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo('extra-1', 'D:/A/extra1.mkv', sourceId, title: '特典 S00E01');

    final VideoLibraryScrapeSweep service = sweep();
    final List<VideoPendingScrapeWork> pending = await service.pendingWorks();
    expect(pending.map((VideoPendingScrapeWork e) => e.work.title), <String>[
      '特典 S00E01',
    ]);

    await service.sweepRound();
    expect(runner.sourceIds, isEmpty);
  });

  // BUG-2586（对齐 Shoko）：哈希就绪时按内容认文件，纯集号标题正是哈希最该
  // 派上用场的场景，照常进批次。
  test('AniDB 哈希就绪时集号标签型标题也自动补刮', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo('extra-1', 'D:/A/extra1.mkv', sourceId, title: '特典 S00E01');

    await sweep(isHashReady: () => true).sweepRound();

    expect(runner.sourceIds, <int>[sourceId]);
    expect(runner.plannedTitles.single, <String>['特典 S00E01']);
  });

  test('AniDB 哈希就绪时已识别作品里没记过文件身份的成员也排队（不进待确认清单）', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo(
      'movie-b',
      'D:/A/Scraped Movie (2021).mkv',
      sourceId,
      title: 'Scraped Movie',
    );
    await seedIdentityForBook('movie-b');
    await addVideo(
      'movie-c',
      'D:/A/Known Movie (2022).mkv',
      sourceId,
      title: 'Known Movie',
    );
    await seedIdentityForBook('movie-c');
    await db.upsertAnidbFileIdentity(
      AnidbFileIdentitiesCompanion(
        ed2k: Value<String>('0123456789abcdef0123456789abcdef'),
        fileSize: Value<int>(1),
        anidbFileId: Value<int?>(1),
        anidbAnimeId: Value<int?>(2),
        anidbEpisodeId: Value<int?>(3),
        filePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable('D:/A/Known Movie (2022).mkv'),
        ),
        resolvedAt: Value<int>(1),
        updatedAt: Value<int>(1),
      ),
    );

    final VideoLibraryScrapeSweep hashOff = sweep(isHashReady: () => false);
    expect(
      await hashOff.sweepAndListPending(),
      isEmpty,
      reason: '两部都有规范身份，待确认清单为空',
    );
    expect(runner.sourceIds, isEmpty, reason: '哈希没就绪不排已识别作品');

    final VideoLibraryScrapeSweep hashOn = sweep(isHashReady: () => true);
    expect(await hashOn.sweepAndListPending(), isEmpty, reason: '哈希待补不改变待确认清单');
    expect(runner.sourceIds, <int>[sourceId]);
    expect(runner.plannedTitles.single, <String>[
      'Scraped Movie',
    ], reason: 'Known Movie 已有文件身份行，不重排');

    runner.sourceIds.clear();
    runner.plannedTitles.clear();
    await hashOn.sweepRound();
    expect(runner.sourceIds, isEmpty, reason: '同一进程只排一次');
  });

  // 按 AniDB 作品拆成多部电影的目录：合集级作品行不存在，但每个成员都有自己带
  // 身份的电影作品行 → 已识别，不进待确认、不反复自动补刮。
  test('成员各自拥有带身份的电影作品行的合集单元算已识别（电影拆分后不再悬着）', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo(
      'm1',
      'D:/A/Bleach Movie 01.mkv',
      sourceId,
      title: 'Bleach Movie 01',
    );
    await addVideo(
      'm2',
      'D:/A/Bleach Movie 02.mkv',
      sourceId,
      title: 'Bleach Movie 02',
    );
    final int collectionId = await db.createMediaCollection(
      'Bleach Movies',
      collectionType: 'playlist',
    );
    await db.addToCollection(collectionId, MediaKind.video, 'm1');
    await db.addToCollection(collectionId, MediaKind.video, 'm2');
    await seedIdentityForBook('m1');
    expect(
      await sweep().sweepAndListPending(),
      hasLength(1),
      reason: '只有一个成员有作品行时仍是待确认',
    );
    expect(runner.sourceIds, <int>[sourceId]);
    runner.sourceIds.clear();

    await seedIdentityForBook('m2');
    expect(
      await sweep().sweepAndListPending(),
      isEmpty,
      reason: '两个成员都各自拥有带身份的作品行 = 已识别',
    );
    expect(runner.sourceIds, isEmpty, reason: '不再自动补刮');
  });

  test('来源刮削开关关闭时既不进队列也不补刮', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      title: 'Unscraped Movie',
    );
    await db.upsertVideoSourceScrapeSettings(
      VideoSourceScrapeSettingsCompanion.insert(
        sourceId: Value<int>(sourceId),
        enabled: const Value<bool>(false),
        updatedAt: 1,
      ),
    );

    final VideoLibraryScrapeSweep service = sweep();
    expect(await service.pendingWorks(), isEmpty);
    await service.sweepRound();
    expect(runner.sourceIds, isEmpty);
  });

  test('自动刮削总闸关闭时不补刮（队列仍可见）', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      title: 'Unscraped Movie',
    );

    final VideoLibraryScrapeSweep service = sweep(isEnabled: () => false);
    expect(await service.pendingWorks(), hasLength(1));
    await service.sweepRound();
    expect(runner.sourceIds, isEmpty);
  });

  // 总闸的根因守卫：库内自动补刮会联网（AniDB 每日标题包，配了客户端身份时还会打
  // httpapi/TMDB），所以它必须挂在一个用户看得见、关得掉的**自己的**偏好上。修前
  // 它借用 video_auto_scrape——那个键的契约明写「不会发起元数据网络请求」、且早已
  // 从设置页撤下，等于给一项后台联网行为配了个不存在的开关。
  group('自动补刮总闸是独立且用户可控的偏好', () {
    test('默认开，读写往返，且与旧的 video_auto_scrape 互不影响', () async {
      final FushiDatabase prefsDb = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(prefsDb.close);
      final PreferencesRepository repo = PreferencesRepository(prefsDb);
      await repo.loadFromDb();

      expect(
        repo.videoLibraryAutoBackfillScrape,
        isTrue,
        reason: '默认开——存量用户升级后行为不变',
      );

      await repo.setVideoLibraryAutoBackfillScrape(false);
      expect(repo.videoLibraryAutoBackfillScrape, isFalse);
      expect(repo.videoAutoScrape, isTrue, reason: '关掉补刮不得连带改动旧的本地封面 sweep 开关');

      await repo.setVideoAutoScrape(false);
      await repo.setVideoLibraryAutoBackfillScrape(true);
      expect(repo.videoAutoScrape, isFalse, reason: '两个键必须是两份独立状态，不是同一个键的两个名字');
      expect(repo.videoLibraryAutoBackfillScrape, isTrue);

      await repo.loadFromDb();
      expect(
        repo.videoLibraryAutoBackfillScrape,
        isTrue,
        reason: '跨 reload 持久化',
      );
    });

    test('sweep 的接线读新偏好，且设置页真画了这个开关', () {
      // sweep 的装配随刮削运行时从 HomePage 搬到了 video_scrape_runtime.dart。
      final String homePage = File(
        'lib/src/pages/implementations/home_page.dart',
      ).readAsStringSync();
      final String runtime = File(
        'lib/src/media/video/metadata/video_scrape_runtime.dart',
      ).readAsStringSync();
      expect(
        runtime,
        matches(
          RegExp(
            r'isAutoBackfillEnabled:\s*\(\)\s*=>\s*'
            r'appModel\.prefsRepo\.videoLibraryAutoBackfillScrape\b',
          ),
        ),
        reason: 'sweep 必须挂在自己的总闸上',
      );
      expect(
        runtime,
        contains('isEnabled: _isAutoBackfillEnabled'),
        reason: '总闸要真的传进 VideoLibraryScrapeSweep',
      );
      for (final String source in <String>[homePage, runtime]) {
        expect(
          source,
          isNot(contains('videoAutoScrape')),
          reason: '不得回退到契约写着「不联网」且用户改不了的 video_auto_scrape',
        );
      }

      final String videoSettings = File(
        'lib/src/settings/settings_schema_video.dart',
      ).readAsStringSync();
      expect(
        videoSettings,
        contains("id: 'video.library.scrape_auto_backfill'"),
        reason: '联网的后台行为必须在设置页有一个能关的开关',
      );
      expect(
        videoSettings,
        contains('setVideoLibraryAutoBackfillScrape'),
        reason: '开关必须真写穿到 sweep 读的那个偏好',
      );
    });
  });

  test('同一作品每进程只自动尝试一次', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      title: 'Unscraped Movie',
    );

    final VideoLibraryScrapeSweep service = sweep();
    await service.sweepRound();
    await service.sweepRound();
    // 查无/歧义的作品永远满足「无规范身份」判据：没有按作品的记账，它们会被
    // 每一轮 sweep 重新塞进批次，白占 AniDB 的进程级限流队列。
    expect(runner.sourceIds, hasLength(1));
    expect(runner.plannedTitles.single, <String>['Unscraped Movie']);
  });

  // 反馈 Fbchzxuq6f：特典（SP / OVA / 预告片）在任何资料源上都没有条目，待确认
  // 判据对它们永远成立。用户「忽略」后：不计入待确认清单（提醒条）、不进自动补刮，
  // 只在已忽略清单里列出；忽略落库（跨调度器实例 = 跨进程），可撤销。
  // 夹具文件名不能带特典标记词（Bonus / Menu / CM / PV…，见
  // video_extra_markers.dart）：带标记的文件按附件分类，根本不进刮削计划
  // （BUG-5260），也就到不了待确认清单。OVA 是宽词、不算标记。
  group('忽略待确认作品', () {
    test('忽略的作品移出待确认清单与自动补刮，列进已忽略清单', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'movie-a',
        'D:/A/Unscraped Movie (2020).mkv',
        sourceId,
        title: 'Unscraped Movie',
      );
      await addVideo(
        'sp-01',
        'D:/A/Unscraped OVA (2019).mkv',
        sourceId,
        title: 'Unscraped OVA',
      );

      final VideoLibraryScrapeSweep first = sweep();
      final List<VideoPendingScrapeWork> before = await first.pendingWorks();
      expect(
        before.map((VideoPendingScrapeWork e) => e.work.stableKey),
        containsAll(<String>['book:movie-a', 'book:sp-01']),
      );

      await first.setWorksIgnored(<String>['book:sp-01'], ignored: true);

      // 新实例 = 重启：忽略必须落库，不是进程内记账。
      final VideoLibraryScrapeSweep service = sweep();
      final List<VideoPendingScrapeWork> pending = await service
          .sweepAndListPending();
      expect(
        pending.map((VideoPendingScrapeWork e) => e.work.stableKey),
        <String>['book:movie-a'],
        reason: '忽略的作品不再计入提醒条',
      );
      expect(runner.plannedTitles.single, <String>[
        'Unscraped Movie',
      ], reason: '忽略的作品不再被自动补刮联网白查');
      final List<VideoPendingScrapeWork> ignored = await service.ignoredWorks();
      expect(
        ignored.map((VideoPendingScrapeWork e) => e.work.stableKey),
        <String>['book:sp-01'],
        reason: '待确认队列里要能看到被忽略的作品，才谈得上撤销',
      );
    });

    test('撤销忽略后作品回到待确认清单；键清空时偏好行被删掉', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'sp-01',
        'D:/A/Unscraped OVA (2019).mkv',
        sourceId,
        title: 'Unscraped OVA',
      );
      final VideoLibraryScrapeSweep service = sweep(isEnabled: () => false);
      await service.setWorksIgnored(<String>['book:sp-01'], ignored: true);
      expect(await service.pendingWorks(), isEmpty);
      expect(
        jsonDecode((await db.getPref(kVideoScrapeIgnoredWorksPrefKey))!),
        <String>['book:sp-01'],
      );

      await service.setWorksIgnored(<String>['book:sp-01'], ignored: false);
      expect(
        (await service.pendingWorks()).map(
          (VideoPendingScrapeWork e) => e.work.stableKey,
        ),
        <String>['book:sp-01'],
      );
      expect(await service.ignoredWorks(), isEmpty);
      expect(await db.getPref(kVideoScrapeIgnoredWorksPrefKey), isNull);
    });

    test('忽略不影响已识别作品；偏好值损坏时当作没忽略任何作品', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'movie-a',
        'D:/A/Unscraped Movie (2020).mkv',
        sourceId,
        title: 'Unscraped Movie',
      );
      await db.setPref(kVideoScrapeIgnoredWorksPrefKey, '{not json');
      final VideoLibraryScrapeSweep service = sweep(isEnabled: () => false);
      expect(
        (await service.pendingWorks()).map(
          (VideoPendingScrapeWork e) => e.work.stableKey,
        ),
        <String>['book:movie-a'],
        reason: '宁可多提醒，也不能因为坏值静默吞掉待确认作品',
      );

      await seedIdentityForBook('movie-a');
      await service.setWorksIgnored(<String>['book:movie-a'], ignored: true);
      expect(await service.pendingWorks(), isEmpty);
      expect(
        await service.ignoredWorks(),
        isEmpty,
        reason: '已有身份的作品不是待确认，也就不出现在已忽略里',
      );
    });
  });

  test('临时失败（504 / 握手失败）按短间隔退避：间隔内不重认领，过了就重试，'
      '不挡 7 天（BUG-2796 / BUG-3072）', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      title: 'Unscraped Movie',
    );
    runner.transientFailure = true;
    DateTime current = DateTime(2026, 10, 9, 12);
    final VideoScrapeSweepLedger ledger = VideoScrapeSweepLedger();

    final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
      database: db,
      memberExists: _allMembersPresent,
      controller: controller,
      now: () => current,
      ledger: ledger,
    );
    await service.sweepRound();
    expect(runner.sourceIds, hasLength(1));

    // 用户库实测：资料源连不上时同一作品 42 秒、甚至 2 秒就被重刮一轮——
    // 临时失败被直接撤账，任何一次触发都会重新认领它。
    current = current.add(const Duration(seconds: 42));
    await service.sweepRound();
    current = current.add(const Duration(minutes: 30));
    await service.sweepRound();
    expect(
      runner.sourceIds,
      hasLength(1),
      reason: '临时失败也是一次尝试，退避间隔内不能被下一次触发重新认领',
    );

    // 过了临时退避间隔就重试：一次资料源宕机不能把作品挡 7 天（BUG-2796）。
    current = current.add(ledger.transientRetryAfter);
    await service.sweepRound();
    expect(runner.sourceIds, hasLength(2), reason: '临时故障不是「查无」，不能被记账挡 7 天');
  });

  test('临时失败的退避跨进程：重启后间隔内不重刮（BUG-3072）', () async {
    final Directory temp = await Directory.systemTemp.createTemp(
      'sweep_ledger_transient_',
    );
    addTearDown(() => temp.delete(recursive: true));
    final File file = File('${temp.path}/ledger.json');
    final int sourceId = await addSource('D:/A');
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      title: 'Unscraped Movie',
    );
    runner.transientFailure = true;
    final DateTime t0 = DateTime(2026, 10, 9, 12);

    VideoLibraryScrapeSweep relaunch(DateTime now) => VideoLibraryScrapeSweep(
      database: db,
      memberExists: _allMembersPresent,
      controller: controller,
      now: () => now,
      ledger: VideoScrapeSweepLedger(file: file),
    );

    await relaunch(t0).sweepRound();
    await relaunch(t0.add(const Duration(minutes: 5))).sweepRound();
    expect(runner.sourceIds, hasLength(1));
    await relaunch(t0.add(const Duration(hours: 2))).sweepRound();
    expect(runner.sourceIds, hasLength(2));
  });

  test('刮削结果变化只重算清单，不发起补刮：补刮批次自己的写入不会启动下一轮（BUG-3072）', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      title: 'Unscraped Movie',
    );
    final VideoLibraryScrapeSweep service = sweep();

    // 结果落库 / 批次结束时视频页调的是它：作品还没自动试过也不在这里认领。
    expect(await service.refreshPendingAfterScrapeResults(), hasLength(1));
    expect(runner.sourceIds, isEmpty, reason: '展示层变更通知（含补刮批次自己写的运行记录）不是补刮请求');

    await service.sweepRound();
    expect(runner.sourceIds, hasLength(1));
    // 批次写完运行记录 → 展示层通知 → 视频页重算待确认数：不得再起一轮。
    await service.refreshPendingAfterScrapeResults();
    await service.refreshPendingAfterScrapeResults();
    expect(runner.sourceIds, hasLength(1));
  });

  test('批次期间被挡下的条目变化请求不丢：批次结束时调度器自己兑现，不依赖视频页'
      '（BUG-2199 / BUG-3072 / BUG-3085）', () async {
    final int sourceId = await addSource('D:/A');
    final _BlockingRunner blocking = _BlockingRunner();
    final VideoSourceScrapeTaskController busyController =
        VideoSourceScrapeTaskController(blocking);
    addTearDown(busyController.dispose);
    final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
      database: db,
      memberExists: _allMembersPresent,
      controller: busyController,
    );
    addTearDown(service.dispose);
    final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;
    final Future<SourceScrapeReport> batch = busyController.scrapeSource(
      source,
    );
    expect(busyController.isBusy, isTrue);

    // 下载入库落在别的批次期间：这次补刮请求只能先记下。
    await addVideo(
      'movie-b',
      'D:/A/Fresh Download (2023).mkv',
      sourceId,
      title: 'Fresh Download',
    );
    await service.sweepAndListPending();
    expect(blocking.plannedTitles, hasLength(1), reason: '批次期间不发第二批');
    // 批次期间的结果变化通知只读：既不兑现也不发批次。
    await service.refreshPendingAfterScrapeResults();
    expect(blocking.plannedTitles, hasLength(1));

    // 视频页没挂载：没有任何人调 refreshPendingAfterScrapeResults。
    blocking.release.complete();
    await batch;
    await service.whenDeferredSettled();
    expect(blocking.plannedTitles.last, <String>[
      'Fresh Download',
    ], reason: '被挡下的是真实的条目变化，批次结束必须由调度器自己兑现');

    // 兑现过一次就清掉：之后的结果变化回到只读，补刮批次自己的写入也不再起新一轮。
    await service.refreshPendingAfterScrapeResults();
    await service.refreshPendingAfterScrapeResults();
    await service.whenDeferredSettled();
    expect(blocking.plannedTitles, hasLength(2));
  });

  test('结果变化通知不再兑现被挡下的请求：与调度器自己的兑现叠在一起也只跑一轮', () async {
    final int sourceId = await addSource('D:/A');
    final _BlockingRunner blocking = _BlockingRunner();
    final VideoSourceScrapeTaskController busyController =
        VideoSourceScrapeTaskController(blocking);
    addTearDown(busyController.dispose);
    final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
      database: db,
      memberExists: _allMembersPresent,
      controller: busyController,
    );
    addTearDown(service.dispose);
    final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;
    final Future<SourceScrapeReport> batch = busyController.scrapeSource(
      source,
    );
    await addVideo(
      'movie-b',
      'D:/A/Fresh Download (2023).mkv',
      sourceId,
      title: 'Fresh Download',
    );
    await service.sweepAndListPending();

    blocking.release.complete();
    await batch;
    // 视频页挂着时批次忙→闲照旧调只读端口。
    await service.refreshPendingAfterScrapeResults();
    await service.whenDeferredSettled();
    expect(blocking.plannedTitles, hasLength(2));
  });

  test('dispose 后在途批次结束不再由这一代调度器发起补刮（controller 换代 / 关停）', () async {
    final int sourceId = await addSource('D:/A');
    final _BlockingRunner blocking = _BlockingRunner();
    final VideoSourceScrapeTaskController busyController =
        VideoSourceScrapeTaskController(blocking);
    addTearDown(busyController.dispose);
    final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
      database: db,
      memberExists: _allMembersPresent,
      controller: busyController,
    );
    final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;
    final Future<SourceScrapeReport> batch = busyController.scrapeSource(
      source,
    );
    await addVideo(
      'movie-b',
      'D:/A/Fresh Download (2023).mkv',
      sourceId,
      title: 'Fresh Download',
    );
    await service.sweepAndListPending();
    service.dispose();

    blocking.release.complete();
    await batch;
    await service.whenDeferredSettled();
    expect(blocking.plannedTitles, hasLength(1));
  });

  group('AI 能力进账本指纹（2026-10-01）', () {
    test('配上 / 换掉 AI 后「试过没中」的作品下一轮立刻重试；能力键不变不重试', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'movie-a',
        'D:/A/Unscraped Movie (2020).mkv',
        sourceId,
        title: 'Unscraped Movie',
      );
      String? aiKey;
      // 同一个实例：能力键必须每轮现取，而不是构造时快照。
      final VideoLibraryScrapeSweep service = sweep(
        aiCapabilityKey: () => aiKey,
      );

      await service.sweepRound();
      await service.sweepRound();
      expect(runner.sourceIds, hasLength(1), reason: '没配 AI：试过没中进 7 天退避');

      aiKey = 'p1|openai|https://api.example|gpt-x';
      await service.sweepRound();
      expect(
        runner.sourceIds,
        hasLength(2),
        reason: '配上 AI 后旧的「没中」不作数，不能再等 7 天',
      );
      expect(runner.plannedTitles.last, <String>['Unscraped Movie']);

      await service.sweepRound();
      expect(runner.sourceIds, hasLength(2), reason: '能力键不变：照常退避');

      aiKey = 'p2|anthropic|https://api.example|claude-x';
      await service.sweepRound();
      expect(runner.sourceIds, hasLength(3), reason: '换了提供商 / 模型同样作废');

      aiKey = null;
      await service.sweepRound();
      expect(runner.sourceIds, hasLength(4), reason: '撤掉 AI 也是换了一套配置');
    });

    test('warnings 里标了临时不可用的 AI 失败只进短退避，过了间隔再试', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'movie-a',
        'D:/A/Unscraped Movie (2020).mkv',
        sourceId,
        title: 'Unscraped Movie',
      );
      runner.aiWarning = 'ai:failed reason=timeout';
      DateTime current = DateTime(2026, 10, 9, 12);
      final VideoScrapeSweepLedger ledger = VideoScrapeSweepLedger();

      final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
        database: db,
        memberExists: _allMembersPresent,
        controller: controller,
        now: () => current,
        ledger: ledger,
        aiCapabilityKey: () => 'p1|m',
      );
      await service.sweepRound();
      await service.sweepRound();
      expect(runner.sourceIds, hasLength(1), reason: '间隔内不重认领（BUG-3072）');
      current = current.add(ledger.transientRetryAfter);
      await service.sweepRound();
      expect(
        runner.sourceIds,
        hasLength(2),
        reason: 'AI 请求失败记在 warnings（作品是待确认），仍是临时失败，不挡 7 天',
      );
    });

    test('warnings 里没标临时不可用的作品照常进退避（对照组）', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'movie-a',
        'D:/A/Unscraped Movie (2020).mkv',
        sourceId,
        title: 'Unscraped Movie',
      );
      runner
        ..aiWarning = 'ai:declined confidence=0.40 reason=two seasons'
        ..aiWarningTransient = false;

      final VideoLibraryScrapeSweep service = sweep(
        aiCapabilityKey: () => 'p1|m',
      );
      await service.sweepRound();
      await service.sweepRound();
      expect(
        runner.sourceIds,
        hasLength(1),
        reason: 'AI 给了结论但不采用 = 真「没中」，不能每轮重问',
      );
    });
  });

  test('下载任务确认过身份的作品即使标题只是集号标签也自动补刮（BUG-2796）', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo('ep-1', 'D:/A/S01E01.mkv', sourceId, title: 'S01E01');
    final int now = DateTime.now().millisecondsSinceEpoch;
    await db.upsertVideoDownloadJob(
      VideoDownloadJobsCompanion.insert(
        jobId: 'job-1',
        resourceProvider: 'nyaa',
        selectedResourceId: 'release',
        metadataProvider: const Value<String?>('mal'),
        externalId: const Value<String?>('63337'),
        mediaKind: 'tv',
        title: 'FX戦士くるみちゃん',
        backendKind: 'embedded',
        fingerprint: 'fp',
        lifecycle: const Value<String>(VideoDownloadJobLifecycle.completed),
        createdAt: now,
        updatedAt: now,
      ),
    );
    await db.upsertVideoDownloadJobFile(
      VideoDownloadJobFilesCompanion.insert(
        jobId: 'job-1',
        backendFileIndex: const Value<int?>(0),
        originalRelativePath: 'S01E01.mkv',
        currentRelativePath: 'S01E01.mkv',
        finalAbsolutePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable('D:/A/S01E01.mkv'),
        ),
        kind: const Value<String>('video'),
        status: const Value<String>(VideoDownloadJobFileStatus.imported),
        createdAt: now,
        updatedAt: now,
      ),
    );

    await sweep().sweepRound();

    expect(runner.plannedTitles.single, <String>['S01E01']);
  });

  test('同一进程内新入库的作品会被后续 sweep 认领（BUG-2199）', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      title: 'Unscraped Movie',
    );

    final VideoLibraryScrapeSweep service = sweep();
    await service.sweepRound();
    expect(runner.plannedTitles.single, <String>['Unscraped Movie']);

    // 下载管线的 import 落库必然晚于进页面那一轮 sweep（实测差 6 秒）。旧实现拿
    // 一个进程级 bool 当幂等键，于是这一条结构上永远刮不到，必须重启 app——正好
    // 废掉 BUG-2004 留下的「无 AniDB 身份的下载作品由自动补刮认领」承诺。
    await addVideo(
      'movie-b',
      'D:/A/Fresh Download (2023).mkv',
      sourceId,
      title: 'Fresh Download',
    );
    await service.sweepRound();

    expect(runner.sourceIds, hasLength(2));
    // 第二轮只带新作品：老作品已经自动试过，不重复打 AniDB。
    expect(runner.plannedTitles.last, <String>['Fresh Download']);
  });

  group('补刮记账跨进程（每次打开 app 不再重刮 / 重哈希）', () {
    late Directory temp;
    late File ledgerFile;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('sweep_ledger_');
      ledgerFile = File('${temp.path}/ledger.json');
    });

    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    VideoLibraryScrapeSweep relaunch(
      DateTime now, {
      String fingerprint = 'cfg-a',
      TmdbChangedTvIdsProbe? probe,
    }) => VideoLibraryScrapeSweep(
      database: db,
      memberExists: _allMembersPresent,
      controller: controller,
      now: () => now,
      ledger: VideoScrapeSweepLedger(file: ledgerFile),
      configFingerprint: fingerprint,
      tmdbChangedTvIds: probe,
    );

    test('查无的作品重启后不再自动重刮；过了重试期、或配置变了才再试', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'movie-a',
        'D:/A/Unscraped Movie (2020).mkv',
        sourceId,
        title: 'Unscraped Movie',
      );
      final DateTime day0 = DateTime(2026, 9, 20, 12);

      await relaunch(day0).sweepRound();
      expect(runner.sourceIds, hasLength(1));
      expect(await ledgerFile.exists(), isTrue);

      // 「重启」= 全新的 sweep 实例、只共享盘上的账本。旧实现记在内存里，
      // 每次打开 app 都把它重新塞进批次、排 AniDB 限流队列。
      await relaunch(day0.add(const Duration(hours: 1))).sweepRound();
      await relaunch(day0.add(const Duration(days: 3))).sweepRound();
      expect(runner.sourceIds, hasLength(1));

      // 换了刮削配置（开了哈希 / 换主源）：上一套配置下的「没中」不作数。
      await relaunch(
        day0.add(const Duration(days: 3)),
        fingerprint: 'cfg-b',
      ).sweepRound();
      expect(runner.sourceIds, hasLength(2));

      // 过了重试期：再自动试一次。
      await relaunch(
        day0.add(const Duration(days: 11)),
        fingerprint: 'cfg-b',
      ).sweepRound();
      expect(runner.sourceIds, hasLength(3));
    });

    test('刷新与 TMDB 变更探针的时刻也跨进程：间隔内重启不再重刷 / 重问', () async {
      final int sourceId = await addSource('D:/A');
      final DateTime now = DateTime(2026, 9, 20, 12);
      await addVideo(
        'show-a',
        'D:/A/Changed Show (2020).mkv',
        sourceId,
        title: 'Changed Show',
      );
      await seedIdentityForBook(
        'show-a',
        tmdbId: 30984,
        updatedAt: now.subtract(const Duration(days: 3)).millisecondsSinceEpoch,
      );
      int probes = 0;
      Future<Set<int>> probe({required DateTime since}) async {
        probes++;
        return <int>{30984};
      }

      await relaunch(now, probe: probe).sweepRound();
      expect(probes, 1);
      expect(runner.plannedTitles.single, <String>['Changed Show']);

      await relaunch(
        now.add(const Duration(hours: 2)),
        probe: probe,
      ).sweepRound();
      expect(probes, 1, reason: '探针间隔跨进程生效');
      expect(runner.sourceIds, hasLength(1), reason: '刚刷过的作品不重刷');
    });

    // 配置指纹明文里有 TMDB key 与 AniDB 账号密码：账本只落摘要。
    test('账本不落明文配置指纹（含凭据），只落摘要', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'movie-a',
        'D:/A/Unscraped Movie (2020).mkv',
        sourceId,
        title: 'Unscraped Movie',
      );
      const String secretFingerprint =
          'tmdb-key-0123\u0000user\u0000anidb-secret-password';

      await relaunch(
        DateTime(2026, 9, 20),
        fingerprint: secretFingerprint,
      ).sweepRound();

      final String onDisk = await ledgerFile.readAsString();
      expect(onDisk, isNot(contains('anidb-secret-password')));
      expect(onDisk, isNot(contains('tmdb-key-0123')));
      expect(
        (jsonDecode(onDisk) as Map<String, Object?>)['fingerprint'],
        VideoScrapeSweepLedger.fingerprintDigest(secretFingerprint),
      );
    });

    test('旧版明文指纹的账本：同一套配置不清账、不重刮，并改写成摘要', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'movie-a',
        'D:/A/Unscraped Movie (2020).mkv',
        sourceId,
        title: 'Unscraped Movie',
      );
      final DateTime day0 = DateTime(2026, 9, 20, 12);
      await relaunch(day0).sweepRound();
      expect(runner.sourceIds, hasLength(1));

      // 还原成旧版本落盘的样子：fingerprint 字段是明文。
      final Map<String, Object?> legacy =
          jsonDecode(await ledgerFile.readAsString()) as Map<String, Object?>;
      legacy['fingerprint'] = 'cfg-a';
      await ledgerFile.writeAsString(jsonEncode(legacy));

      await relaunch(day0.add(const Duration(hours: 1))).sweepRound();
      expect(runner.sourceIds, hasLength(1), reason: '升级后同一套配置不该平白重刮');
      expect(
        (jsonDecode(await ledgerFile.readAsString())
            as Map<String, Object?>)['fingerprint'],
        VideoScrapeSweepLedger.fingerprintDigest('cfg-a'),
        reason: '旧明文要被改写成摘要',
      );
    });

    test('账本文件损坏时当作空账本，照常补刮', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'movie-a',
        'D:/A/Unscraped Movie (2020).mkv',
        sourceId,
        title: 'Unscraped Movie',
      );
      await ledgerFile.writeAsString('{not json');

      await relaunch(DateTime(2026, 9, 20)).sweepRound();
      expect(runner.sourceIds, hasLength(1));
    });
  });

  test('批次在跑时重复触发直接回上一份清单，不重新规划也不发批次', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      title: 'Unscraped Movie',
    );
    final _BlockingRunner blocking = _BlockingRunner();
    final VideoSourceScrapeTaskController busyController =
        VideoSourceScrapeTaskController(blocking);
    addTearDown(busyController.dispose);
    final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
      database: db,
      memberExists: _allMembersPresent,
      controller: busyController,
      isEnabled: () => false,
    );
    expect(await service.sweepAndListPending(), hasLength(1));

    final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;
    final Future<SourceScrapeReport> batch = busyController.scrapeSource(
      source,
    );
    expect(busyController.isBusy, isTrue);
    // 批次期间新入库一部：清单先不重算（每次重算 = 全来源重新规划 + 逐作品
    // 查身份，批次里每写一部就触发一次），批次结束后库页会再触发一轮。
    await addVideo(
      'movie-b',
      'D:/A/Another Movie (2021).mkv',
      sourceId,
      title: 'Another Movie',
    );
    expect(await service.sweepAndListPending(), hasLength(1));

    blocking.release.complete();
    await batch;
    // 批次期间那次触发被记下，批次结束时调度器自己兑现（BUG-3085）；等它跑完。
    await service.whenDeferredSettled();
    expect(await service.sweepAndListPending(), hasLength(2));
  });

  group('计划 / 批次失败不吞（video-14）', () {
    late _RecordingEngineLog log;
    late EngineLogSink previousLog;

    setUp(() {
      previousLog = engineLog;
      engineLog = log = _RecordingEngineLog();
    });

    tearDown(() => engineLog = previousLog);

    test('计划失败：留痕、沿用上一份清单、不发批次；恢复后照常', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'movie-a',
        'D:/A/Unscraped Movie (2020).mkv',
        sourceId,
        title: 'Unscraped Movie',
      );
      bool broken = false;
      final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
        database: db,
        memberExists: (String _) async =>
            broken ? throw StateError('disk probe exploded') : true,
        controller: controller,
      );
      expect(await service.sweepAndListPending(), hasLength(1));
      expect(runner.plannedTitles, <List<String>>[
        <String>['Unscraped Movie'],
      ]);
      expect(log.sources, isEmpty);

      // 新入库一部没试过的作品：计划成功的话它会进清单并被认领。
      await addVideo(
        'movie-b',
        'D:/A/Another Movie (2021).mkv',
        sourceId,
        title: 'Another Movie',
      );
      broken = true;
      final List<VideoPendingScrapeWork> afterFailure = await service
          .sweepAndListPending();

      expect(
        afterFailure.map((VideoPendingScrapeWork e) => e.work.title),
        <String>['Unscraped Movie'],
        reason: '失败不能把上一份待确认清单盖成空（提醒条会凭空消失）',
      );
      expect(log.sources, <String>['VideoLibraryScrapeSweep.plan']);
      expect(runner.plannedTitles, hasLength(1), reason: '计划失败的这一轮不发批次');

      broken = false;
      expect(await service.sweepAndListPending(), hasLength(2));
      expect(runner.plannedTitles.last, <String>['Another Movie']);
      expect(log.sources, hasLength(1), reason: '恢复后不再记错');
    });

    test('批次失败：不抛给页面、清单照常返回，但原因留痕', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'movie-a',
        'D:/A/Unscraped Movie (2020).mkv',
        sourceId,
        title: 'Unscraped Movie',
      );
      final VideoSourceScrapeTaskController throwing =
          VideoSourceScrapeTaskController(_ThrowingRunner());
      addTearDown(throwing.dispose);
      final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
        database: db,
        memberExists: _allMembersPresent,
        controller: throwing,
      );

      expect(await service.sweepAndListPending(), hasLength(1));
      expect(log.sources, contains('VideoLibraryScrapeSweep.batch'));
    });
  });

  group('一轮计划的读库次数与来源 / 作品数无关（video-36j）', () {
    test('三个来源：三张整表各读一次、身份两条查询', () async {
      final _SelectCounter counter = _SelectCounter();
      final FushiDatabase counted = FushiDatabase.forTesting(
        NativeDatabase.memory().interceptWith(counter),
      );
      addTearDown(counted.close);
      for (final String root in <String>['D:/A', 'D:/B', 'D:/C']) {
        final int sourceId = await counted.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: root,
            mediaKind: 'video',
            rootPath: root,
            createdAt: 1,
          ),
        );
        for (int i = 0; i < 4; i++) {
          await counted.upsertVideoBook(
            VideoBooksCompanion(
              bookUid: Value<String>('$root-$i'),
              title: Value<String>('Movie $root $i'),
              videoPath: Value<StoredPath?>(
                rootRegistry.toStored('$root/Movie $i (202$i).mkv'),
              ),
              sourceId: Value<int?>(sourceId),
            ),
          );
        }
      }
      final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
        database: counted,
        memberExists: _allMembersPresent,
        controller: controller,
      );
      counter.selects.clear();

      expect(await service.pendingWorks(), hasLength(12));

      // 第 3 批 H1：视频库的读模型是视图 `video_book_entries`（`video_books` 左连进度投影）。
      expect(counter.countFrom('video_book_entries'), 1);
      expect(counter.countFrom('video_books'), 0);
      expect(counter.countFrom('media_collection_items'), 1);
      expect(counter.countFrom('media_collections'), 1);
      expect(counter.countFrom('video_metadata_works'), 1);
      expect(counter.countFrom('video_metadata_provider_identities'), 1);
    });

    test('批量身份索引与单作品判据逐例同口径', () async {
      final int sourceId = await addSource('D:/A');
      // 独立电影：有身份 / 有作品行没身份 / 没作品行。
      await addVideo('solo-id', 'D:/A/Solo One (2020).mkv', sourceId);
      await seedIdentityForBook('solo-id');
      await addVideo('solo-bare', 'D:/A/Solo Two (2021).mkv', sourceId);
      await db
          .into(db.videoMetadataWorks)
          .insert(
            VideoMetadataWorksCompanion.insert(
              bookUid: const Value<String?>('solo-bare'),
              mediaType: 'movie',
              title: 'bare',
              updatedAt: 1,
            ),
          );
      await addVideo('solo-none', 'D:/A/Solo Three (2022).mkv', sourceId);
      // 合集：合集行带身份 / 成员各自带身份 / 只有部分成员带身份。
      Future<int> series(String name, List<String> uids) async {
        final int id = await db.createMediaCollection(
          name,
          collectionType: 'playlist',
        );
        for (int i = 0; i < uids.length; i++) {
          await addVideo(uids[i], 'D:/A/$name/$name - 0${i + 1}.mkv', sourceId);
          await db.addToCollection(id, MediaKind.video, uids[i]);
        }
        return id;
      }

      final int owned = await series('Owned', <String>['o1', 'o2']);
      final int ownedWork = await db
          .into(db.videoMetadataWorks)
          .insert(
            VideoMetadataWorksCompanion.insert(
              collectionId: Value<int?>(owned),
              mediaType: 'tv',
              title: 'owned',
              updatedAt: 1,
            ),
          );
      await db
          .into(db.videoMetadataProviderIdentities)
          .insert(
            VideoMetadataProviderIdentitiesCompanion.insert(
              identityKey: 'work:$ownedWork:anidb',
              workId: Value<int?>(ownedWork),
              provider: 'anidb',
              externalId: '9',
              updatedAt: 1,
            ),
          );
      await series('Split', <String>['s1', 's2']);
      await seedIdentityForBook('s1');
      await seedIdentityForBook('s2');
      await series('Half', <String>['h1', 'h2']);
      await seedIdentityForBook('h1');

      final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;
      final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
        db,
      ).plan(source);
      final List<VideoSourceScrapeWork> viaSnapshot =
          await VideoSourceWorkPlanner(
            db,
          ).plan(source, snapshot: await VideoLibraryPlanSnapshot.load(db));
      expect(
        viaSnapshot.map((VideoSourceScrapeWork w) => w.stableKey),
        works.map((VideoSourceScrapeWork w) => w.stableKey),
        reason: '传入快照与自己读表产出同一份计划',
      );
      final VideoCanonicalIdentityIndex index =
          await VideoCanonicalIdentityIndex.load(db);
      final Map<String, bool> batched = <String, bool>{
        for (final VideoSourceScrapeWork work in works)
          work.stableKey: index.hasIdentity(work),
      };
      final Map<String, bool> single = <String, bool>{
        for (final VideoSourceScrapeWork work in works)
          work.stableKey: await hasCanonicalVideoMetadataIdentity(db, work),
      };

      expect(batched, hasLength(6));
      expect(batched, single);
      expect(batched.values.where((bool v) => v), hasLength(3));
    });
  });

  group('资料刷新（Shoko UpdateShow + /tv/changes 增量）', () {
    final DateTime now = DateTime(2026, 9, 20, 12);

    test('探针命中的已识别剧重刷，没变的不动，探针在间隔内只问一次', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'show-a',
        'D:/A/Changed Show (2020).mkv',
        sourceId,
        title: 'Changed Show',
      );
      await addVideo(
        'show-b',
        'D:/A/Quiet Show (2021).mkv',
        sourceId,
        title: 'Quiet Show',
      );
      final int scrapedAt = now
          .subtract(const Duration(days: 3))
          .millisecondsSinceEpoch;
      await seedIdentityForBook('show-a', tmdbId: 30984, updatedAt: scrapedAt);
      await seedIdentityForBook('show-b', tmdbId: 777, updatedAt: scrapedAt);
      final List<DateTime> probed = <DateTime>[];
      final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
        database: db,
        memberExists: _allMembersPresent,
        controller: controller,
        now: () => now,
        tmdbChangedTvIds: ({required DateTime since}) async {
          probed.add(since);
          return <int>{30984, 42};
        },
      );
      await service.sweepRound();
      expect(probed, hasLength(1));
      expect(
        probed.single,
        DateTime.fromMillisecondsSinceEpoch(scrapedAt),
        reason: 'since = 最早一次刮削',
      );
      expect(runner.plannedTitles.single, <String>['Changed Show']);
      expect(runner.runScopes.single, 'sweep');

      // 间隔内再 sweep：不再问 TMDB，也不重复刷同一部。
      await service.sweepRound();
      expect(probed, hasLength(1));
      expect(runner.sourceIds, hasLength(1));
    });

    test('上次刮削超过 staleAfter 的作品不问探针直接重刷，每轮有上限', () async {
      final int sourceId = await addSource('D:/A');
      final int old = now
          .subtract(const Duration(days: 40))
          .millisecondsSinceEpoch;
      for (int i = 0; i < 3; i++) {
        await addVideo(
          'old-$i',
          'D:/A/Old Show $i (2019).mkv',
          sourceId,
          title: 'Old Show $i',
        );
        await seedIdentityForBook('old-$i', tmdbId: 100 + i, updatedAt: old);
      }
      int probes = 0;
      final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
        database: db,
        memberExists: _allMembersPresent,
        controller: controller,
        now: () => now,
        maxRefreshPerSweep: 2,
        tmdbChangedTvIds: ({required DateTime since}) async {
          probes++;
          return const <int>{};
        },
      );
      await service.sweepRound();
      expect(probes, 0, reason: '全是过期作品，没有需要问 changes 的');
      expect(runner.plannedTitles.single, hasLength(2), reason: '每轮最多 2 部');
    });

    test('没有探针时只刷过期作品；探针抛错这一轮不刷、不炸', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'show-a',
        'D:/A/Recent Show (2020).mkv',
        sourceId,
        title: 'Recent Show',
      );
      await seedIdentityForBook(
        'show-a',
        tmdbId: 30984,
        updatedAt: now.subtract(const Duration(days: 1)).millisecondsSinceEpoch,
      );
      await VideoLibraryScrapeSweep(
        database: db,
        memberExists: _allMembersPresent,
        controller: controller,
        now: () => now,
      ).sweepRound();
      expect(runner.sourceIds, isEmpty);
      await VideoLibraryScrapeSweep(
        database: db,
        memberExists: _allMembersPresent,
        controller: controller,
        now: () => now,
        tmdbChangedTvIds: ({required DateTime since}) async =>
            throw StateError('tmdb down'),
      ).sweepRound();
      expect(runner.sourceIds, isEmpty);
    });
  });

  group('AniDB 标题目录摘要存量作品自动补全（拍板台 left3563）', () {
    final DateTime now = DateTime(2026, 9, 20, 12);
    final int recent = now
        .subtract(const Duration(days: 1))
        .millisecondsSinceEpoch;

    /// 种一部主身份是 AniDB 的已识别作品，details 快照按 [catalogOnly] 决定是标题
    /// 目录摘要还是完整 anime XML。
    Future<void> seedAniDbWork(
      String bookUid, {
      required bool catalogOnly,
      bool primary = true,
      int? updatedAt,
    }) async {
      final int workId = await db
          .into(db.videoMetadataWorks)
          .insert(
            VideoMetadataWorksCompanion.insert(
              bookUid: Value<String?>(bookUid),
              mediaType: 'tv',
              title: 'seeded',
              updatedAt: updatedAt ?? recent,
            ),
          );
      final String identityKey = 'anidb:$workId';
      await db
          .into(db.videoMetadataProviderIdentities)
          .insert(
            VideoMetadataProviderIdentitiesCompanion.insert(
              identityKey: identityKey,
              workId: Value<int?>(workId),
              provider: 'anidb',
              externalId: '${1000 + workId}',
              isPrimary: Value<bool>(primary),
              updatedAt: 1,
            ),
          );
      await db.replaceVideoMetadataRawSnapshots(
        identityKey,
        <VideoMetadataRawSnapshotsCompanion>[
          VideoMetadataRawSnapshotsCompanion.insert(
            identityKey: identityKey,
            snapshotKind: 'details',
            rawJson: jsonEncode(
              catalogOnly
                  ? <String, Object?>{'anidbCatalogOnly': true}
                  : <String, Object?>{
                      'aid': 1000 + workId,
                      'type': 'TV Series',
                    },
            ),
            fetchedAt: 1,
          ),
        ],
      );
    }

    test('只挑主身份 AniDB 且快照仍是摘要的作品', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo('cat', 'D:/A/Catalog Show (2020).mkv', sourceId);
      await addVideo('full', 'D:/A/Full Show (2020).mkv', sourceId);
      await addVideo('xref', 'D:/A/Xref Show (2020).mkv', sourceId);
      await seedAniDbWork('cat', catalogOnly: true);
      await seedAniDbWork('full', catalogOnly: false);
      await seedAniDbWork('xref', catalogOnly: true, primary: false);
      final Set<int> ids = await anidbCatalogOnlyVideoWorkIds(db);
      expect(ids, hasLength(1));
      final VideoMetadataWorkRow? cat = await db.getVideoMetadataWorkByBook(
        'cat',
      );
      expect(ids.single, cat!.id);
    });

    test('XML 拿得到：最近刚刮过的摘要作品也立即补刮，完整的不动；间隔内不重复', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'cat',
        'D:/A/Catalog Show (2020).mkv',
        sourceId,
        title: 'Catalog Show',
      );
      await addVideo(
        'full',
        'D:/A/Full Show (2020).mkv',
        sourceId,
        title: 'Full Show',
      );
      await seedAniDbWork('cat', catalogOnly: true);
      await seedAniDbWork('full', catalogOnly: false);
      final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
        database: db,
        memberExists: _allMembersPresent,
        controller: controller,
        now: () => now,
        isAniDbDetailReady: () => true,
      );
      await service.sweepRound();
      expect(runner.plannedTitles.single, <String>['Catalog Show']);
      expect(runner.runScopes.single, 'sweep');

      await service.sweepRound();
      expect(runner.sourceIds, hasLength(1), reason: '刷新间隔内不再重刮同一部');
    });

    test('XML 拿不到（没登记 / 被拒 / 封禁）时不排队', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo('cat', 'D:/A/Catalog Show (2020).mkv', sourceId);
      await seedAniDbWork('cat', catalogOnly: true);
      await VideoLibraryScrapeSweep(
        database: db,
        memberExists: _allMembersPresent,
        controller: controller,
        now: () => now,
        isAniDbDetailReady: () => false,
      ).sweepRound();
      expect(runner.sourceIds, isEmpty);
    });

    test('摘要补全排在过期重刷前面，且与之合算每轮上限', () async {
      final int sourceId = await addSource('D:/A');
      final int old = now
          .subtract(const Duration(days: 40))
          .millisecondsSinceEpoch;
      for (int i = 0; i < 2; i++) {
        await addVideo(
          'old-$i',
          'D:/A/Old Show $i (2019).mkv',
          sourceId,
          title: 'Old Show $i',
        );
        await seedAniDbWork('old-$i', catalogOnly: false, updatedAt: old);
      }
      for (int i = 0; i < 2; i++) {
        await addVideo(
          'cat-$i',
          'D:/A/Catalog Show $i (2020).mkv',
          sourceId,
          title: 'Catalog Show $i',
        );
        await seedAniDbWork('cat-$i', catalogOnly: true);
      }
      await VideoLibraryScrapeSweep(
        database: db,
        memberExists: _allMembersPresent,
        controller: controller,
        now: () => now,
        maxRefreshPerSweep: 3,
        isAniDbDetailReady: () => true,
      ).sweepRound();
      final List<String> titles = runner.plannedTitles.single;
      expect(titles, hasLength(3));
      expect(titles, containsAll(<String>['Catalog Show 0', 'Catalog Show 1']));
    });
  });

  test('sweepAndListPending 回传待确认清单，总闸关时也照常回传', () async {
    final int sourceId = await addSource('D:/A');
    await addVideo(
      'movie-a',
      'D:/A/Unscraped Movie (2020).mkv',
      sourceId,
      title: 'Unscraped Movie',
    );
    await addVideo(
      'movie-b',
      'D:/A/Scraped Movie (2021).mkv',
      sourceId,
      title: 'Scraped Movie',
    );
    await seedIdentityForBook('movie-b');

    final List<VideoPendingScrapeWork> pending = await sweep(
      isEnabled: () => false,
    ).sweepAndListPending();

    // 「不自动刮」不等于「不告诉用户有东西待确认」：提醒条的数字来自这份清单。
    expect(runner.sourceIds, isEmpty);
    expect(pending.map((VideoPendingScrapeWork e) => e.work.title), <String>[
      'Unscraped Movie',
    ]);
  });

  group('planScrapeWorksForCollection（「重刮这一个合集」的定位入口）', () {
    /// 建一个多成员合集并返回 id —— 计划器只把**多成员**合集当剧集作品单元。
    Future<int> addCollection(
      String name,
      int sourceId, {
      required List<String> uids,
    }) async {
      for (final String uid in uids) {
        await addVideo(uid, 'D:/A/$uid.mkv', sourceId, title: uid);
      }
      final int id = await db.createMediaCollection(name);
      for (final String uid in uids) {
        await db.addToCollection(id, MediaKind.video, uid);
      }
      return id;
    }

    test('按 stableKey 命中该合集的作品单元，并带回它所属的来源行', () async {
      final int sourceId = await addSource('D:/A');
      final int id = await addCollection(
        'Show',
        sourceId,
        uids: <String>['s-e1', 's-e2'],
      );

      final List<VideoPendingScrapeWork> planned =
          await planScrapeWorksForCollection(db, id);

      expect(planned, hasLength(1));
      expect(planned.single.source.id, sourceId);
      expect(planned.single.work.stableKey, 'collection:$id');
      expect(planned.single.work.collection?.id, id);
    });

    test('同名合集不会认错——匹配的是 stableKey 不是标题', () async {
      final int sourceId = await addSource('D:/A');
      final int first = await addCollection(
        'Show',
        sourceId,
        uids: <String>['a-e1', 'a-e2'],
      );
      final int second = await addCollection(
        'Show',
        sourceId,
        uids: <String>['b-e1', 'b-e2'],
      );

      expect(
        (await planScrapeWorksForCollection(
          db,
          first,
        )).single.work.collection?.id,
        first,
      );
      expect(
        (await planScrapeWorksForCollection(
          db,
          second,
        )).single.work.collection?.id,
        second,
      );
    });

    test('合集不在任何本地来源的计划里时返回空列表（调用方据此给可见提示）', () async {
      final int orphan = await db.createMediaCollection('No members');
      expect(await planScrapeWorksForCollection(db, orphan), isEmpty);
    });

    test('单成员合集回落到成员的 book 单元，而不是报「不在刮削计划里」（BUG-2433）', () async {
      // 用户真实数据形状：合集「<名> 播放列表」只有一个成员，成员标题是纯集号
      // 标签 S00E01。单成员被 multiMemberCollectionIdByVideoUid 的 >=2 判据剔除，
      // 计划里它是 book 单元；旧实现只认 collection:<id>，于是必然死胡同。
      final int sourceId = await addSource('D:/video');
      await addVideo(
        'video/Kimi no Na wa - S00E01',
        'D:/video/Kimi no Na wa/Season 00/Kimi no Na wa - S00E01.mkv',
        sourceId,
        title: 'S00E01',
      );
      final int id = await db.createMediaCollection(
        'Kimi no Na wa 播放列表',
        collectionType: 'playlist',
      );
      await db.addToCollection(
        id,
        MediaKind.video,
        'video/Kimi no Na wa - S00E01',
      );

      final List<VideoPendingScrapeWork> planned =
          await planScrapeWorksForCollection(db, id);

      expect(planned, hasLength(1));
      expect(planned.single.source.id, sourceId);
      expect(planned.single.work.collection, isNull);
      expect(
        planned.single.work.stableKey,
        'book:video/Kimi no Na wa - S00E01',
      );
    });

    test('多片无集号合集返回全部候选，调用方须让用户选而不是默选第一个', () async {
      final int sourceId = await addSource('/movies');
      await addVideo(
        'movie-a',
        '/movies/A Movie (2020).mkv',
        sourceId,
        title: 'A Movie',
      );
      await addVideo(
        'movie-b',
        '/movies/B Movie (2021).mkv',
        sourceId,
        title: 'B Movie',
      );
      final int id = await db.createMediaCollection(
        'Weekend playlist',
        collectionType: 'playlist',
      );
      await db.addToCollection(id, MediaKind.video, 'movie-a');
      await db.addToCollection(id, MediaKind.video, 'movie-b');

      final List<VideoPendingScrapeWork> planned =
          await planScrapeWorksForCollection(db, id);

      expect(planned, hasLength(2));
      expect(
        planned.map((VideoPendingScrapeWork entry) => entry.work.stableKey),
        containsAll(<String>['book:movie-a', 'book:movie-b']),
      );
    });

    test('合集级单元存在时只返回它，不把并存的无集号成员一起带出来', () async {
      // 同一合集里有集号的成员进合集级单元、无集号的成员各自成 book 单元；此时
      // 「重刮这个合集」的答案仍是合集级单元（既有行为一字不变）。
      final int sourceId = await addSource('D:/A');
      final int id = await addCollection(
        'Show',
        sourceId,
        uids: <String>['s-e1', 's-e2'],
      );
      await addVideo(
        'bonus',
        'D:/A/Director Interview.mkv',
        sourceId,
        title: 'Director Interview',
      );
      await db.addToCollection(id, MediaKind.video, 'bonus');

      final List<VideoPendingScrapeWork> planned =
          await planScrapeWorksForCollection(db, id);

      expect(planned, hasLength(1));
      expect(planned.single.work.stableKey, 'collection:$id');
    });

    test('成员只存在于非 local 来源时返回空列表', () async {
      final int remoteId = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'remote',
          mediaKind: 'video',
          rootPath: 'remote://lib',
          createdAt: 1,
          transport: const Value<String>('interconnect'),
        ),
      );
      await addVideo(
        'remote-1',
        'remote://lib/Movie.mkv',
        remoteId,
        title: 'Movie',
      );
      final int id = await db.createMediaCollection('Remote only');
      await db.addToCollection(id, MediaKind.video, 'remote-1');

      expect(await planScrapeWorksForCollection(db, id), isEmpty);
    });
  });

  group('planScrapeWorkForVideoBook（「重刮这一个视频」的定位入口，BUG-2737）', () {
    test('不在任何合集里的独立电影命中它自己的 book 单元', () async {
      // 用户真实形状：一部电影直接挂在来源下、没进任何合集——合集菜单那条入口
      // 对它是断头路，这里必须能定位到。
      final int sourceId = await addSource('D:/movies');
      await addVideo(
        'liz',
        'D:/movies/Liz and the Blue Bird (2018).mkv',
        sourceId,
        title: 'リズと青い鳥',
      );

      final VideoPendingScrapeWork? planned = await planScrapeWorkForVideoBook(
        db,
        'liz',
      );

      expect(planned, isNotNull);
      expect(planned!.source.id, sourceId);
      expect(planned.work.stableKey, 'book:liz');
      expect(planned.work.title, 'リズと青い鳥');
    });

    test('剧集里的一集命中整部剧的合集单元（身份是作品级的）', () async {
      final int sourceId = await addSource('D:/A');
      for (final String uid in <String>['s-e1', 's-e2']) {
        await addVideo(uid, 'D:/A/$uid.mkv', sourceId, title: uid);
      }
      final int id = await db.createMediaCollection('Show');
      await db.addToCollection(id, MediaKind.video, 's-e1');
      await db.addToCollection(id, MediaKind.video, 's-e2');

      final VideoPendingScrapeWork? planned = await planScrapeWorkForVideoBook(
        db,
        's-e2',
      );

      expect(planned?.work.stableKey, 'collection:$id');
      expect(planned?.work.title, 'Show');
    });

    test('只看视频自己的来源：同名文件在别的来源里不会认错', () async {
      final int a = await addSource('D:/A');
      final int b = await addSource('D:/B');
      await addVideo('a-movie', 'D:/A/Movie.mkv', a, title: 'Movie');
      await addVideo('b-movie', 'D:/B/Movie.mkv', b, title: 'Movie');

      final VideoPendingScrapeWork? planned = await planScrapeWorkForVideoBook(
        db,
        'b-movie',
      );

      expect(planned?.source.id, b);
      expect(planned?.work.stableKey, 'book:b-movie');
    });

    test('视频不存在 / 来源非 local 时返回 null（调用方据此给可见提示）', () async {
      expect(await planScrapeWorkForVideoBook(db, 'missing'), isNull);

      final int remoteId = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'remote',
          mediaKind: 'video',
          rootPath: 'remote://lib',
          createdAt: 1,
          transport: const Value<String>('interconnect'),
        ),
      );
      await addVideo(
        'remote-1',
        'remote://lib/Movie.mkv',
        remoteId,
        title: 'Movie',
      );
      expect(await planScrapeWorkForVideoBook(db, 'remote-1'), isNull);
    });

    test('入口判据 videoBookHasScrapePlan 与计划器定位逐例同口径', () async {
      // 库页菜单只用纯函数判据决定画不画「重新刮削」；它与真跑计划器的结果但凡
      // 分叉，就会画出点了必然扑空的按钮（或反过来藏掉能用的入口）。
      final int series = await addSource('D:/series');
      final int folder = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'folder',
          mediaKind: 'video',
          rootPath: 'D:/folder',
          createdAt: 1,
          videoGroupingMode: const Value<String>('folder'),
        ),
      );
      final int remote = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'remote',
          mediaKind: 'video',
          rootPath: 'remote://lib',
          createdAt: 1,
          transport: const Value<String>('interconnect'),
        ),
      );
      await addVideo('movie', 'D:/series/Liz (2018).mkv', series);
      await addVideo('ncop', 'D:/series/Liz NCOP.mkv', series);
      // 原声专辑曲目：拿曲名去动画资料源搜只会失败或误绑，不进刮削计划。
      await addVideo('ost', 'D:/series/OST/01 - One more tea.flac', series);
      await addVideo('in-folder', 'D:/folder/Movie.mkv', folder);
      await addVideo('remote', 'remote://lib/Movie.mkv', remote);
      final int oneShot = await addOneShotSource('D:/once');
      await addVideo('one-shot', 'D:/once/Movie.mkv', oneShot);
      // 无来源本机视频（拍板台 gtpgyff3l7-oneshot-scrape 方案 b）：路径用临时目录，
      // 各平台都是绝对路径。
      await addLooseVideo(
        'manual',
        '${Directory.systemTemp.path}/Liz (2018).mkv',
      );
      await addLooseVideo('loose-url', 'https://example.com/live/ep1.m3u8');
      await addLooseVideo(
        'loose-folder',
        '${Directory.systemTemp.path}/Folder/Movie.mkv',
        groupingMode: 'folder',
      );

      final Map<String, bool> expected = <String, bool>{
        'movie': true,
        'ncop': false,
        'ost': false,
        'in-folder': false,
        'remote': false,
        'one-shot': false,
        'manual': true,
        'loose-url': false,
        'loose-folder': false,
      };
      for (final MapEntry<String, bool> entry in expected.entries) {
        final VideoBookRow book = (await db.getVideoBookByBookUid(entry.key))!;
        final SourceLibraryRow? source = book.sourceId == null
            ? null
            : await db.getMediaSourceById(book.sourceId!);
        expect(
          videoBookHasScrapePlan(book, source),
          entry.value,
          reason: '${entry.key}：入口判据',
        );
        expect(
          await planScrapeWorkForVideoBook(db, entry.key) != null,
          entry.value,
          reason: '${entry.key}：计划器定位与入口判据必须一致',
        );
      }
    });
  });
  // 拍板台 gtpgyff3l7-oneshot-scrape（方案 b）：「仅此一次」导入扫完删掉临时来源行，
  // 视频的 sourceId 归 NULL。修前它们永远进不了自动补刮 / 右键重刮 / ctl 刮削；
  // 扫描期间补刮又会对临时行立项，行删掉后写 sidecar 记账报 FK 787。
  group('「仅此一次」导入的视频与无来源本机视频', () {
    String loosePath(String name) => '${Directory.systemTemp.path}/$name';

    test('临时行存活期间不立项；行删掉后归无来源范围照常补刮', () async {
      // 生产库开着外键（删来源时 video_books.source_id 靠 FK setNull 归 NULL）。
      await db.customStatement('PRAGMA foreign_keys = ON');
      final int temp = await addOneShotSource(loosePath('once'));
      await addVideo(
        'once-movie',
        loosePath('once/Liz and the Blue Bird (2018).mkv'),
        temp,
        title: 'Liz and the Blue Bird',
      );

      expect(await sweep().pendingWorks(), isEmpty, reason: '临时行随时会被删，不立项');
      await sweep().sweepRound();
      expect(runner.sourceIds, isEmpty);

      await db.deleteMediaSource(temp);
      expect((await db.getVideoBookByBookUid('once-movie'))!.sourceId, isNull);

      final List<VideoPendingScrapeWork> pending = await sweep().pendingWorks();
      expect(
        pending.map((VideoPendingScrapeWork e) => e.work.stableKey),
        <String>['book:once-movie'],
      );
      expect(isSourcelessVideoScrapeScope(pending.single.source), isTrue);

      await sweep().sweepRound();
      expect(runner.sourceIds, <int>[kSourcelessLocalVideoScrapeScopeId]);
      expect(runner.plannedTitles.single, <String>['Liz and the Blue Bird']);
      expect(runner.runScopes.single, 'sweep');
    });

    test('右键重刮 / 合集重刮能定位到无来源视频的作品单元', () async {
      await addLooseVideo('loose-movie', loosePath('Movie (2024).mkv'));
      for (final String uid in <String>['loose-e1', 'loose-e2']) {
        await addLooseVideo(uid, loosePath('Show/Show S01E0${uid[7]}.mkv'));
      }
      final int collectionId = await db.createMediaCollection('Show');
      await db.addToCollection(collectionId, MediaKind.video, 'loose-e1');
      await db.addToCollection(collectionId, MediaKind.video, 'loose-e2');

      final VideoPendingScrapeWork? movie = await planScrapeWorkForVideoBook(
        db,
        'loose-movie',
      );
      expect(movie?.work.stableKey, 'book:loose-movie');
      expect(isSourcelessVideoScrapeScope(movie!.source), isTrue);

      final List<VideoPendingScrapeWork> show =
          await planScrapeWorksForCollection(db, collectionId);
      expect(show.map((VideoPendingScrapeWork e) => e.work.stableKey), <String>[
        'collection:$collectionId',
      ]);
      expect(show.single.work.members, hasLength(2));
    });

    test('无来源范围只收本机文件：URL 视频、目录分组导入、有来源的视频都不在内', () async {
      final int sourceId = await addSource('D:/A');
      await addVideo('sourced', 'D:/A/Sourced Movie (2020).mkv', sourceId);
      await addLooseVideo('loose', loosePath('Loose Movie (2021).mkv'));
      await addLooseVideo('url', 'https://example.com/Movie.mkv');
      await addLooseVideo(
        'folder',
        loosePath('Folder/Movie (2022).mkv'),
        groupingMode: 'folder',
      );

      final List<VideoSourceScrapeWork> works = await VideoSourceWorkPlanner(
        db,
      ).plan(sourcelessLocalVideoScrapeScope);

      expect(works.map((VideoSourceScrapeWork w) => w.stableKey), <String>[
        'book:loose',
      ]);
    });

    test('挂起原因按无来源范围读 source_id 为 NULL 的运行', () async {
      await addLooseVideo('loose', loosePath('Loose Movie (2021).mkv'));
      await db.insertVideoSourceScrapeRun(
        VideoSourceScrapeRunsCompanion.insert(
          scope: 'sweep',
          status: 'completed',
          startedAt: 1,
          updatedAt: 1,
          pendingConfirmations: const Value<int>(1),
        ),
      );

      expect(
        await db.getUnresolvedVideoSourceScrapeRuns(sourceId: null),
        hasLength(1),
      );
      expect(await db.getUnresolvedVideoSourceScrapeRuns(sourceId: 1), isEmpty);
    });
  });

  // 服务端把一次补刮登记成带终态的任务：终态只能来自「这一轮自己的结果」，不能靠
  // 调用方 await 一个可能立刻返回的调用后猜。
  group('一轮补刮给出自己的结果（sweepRound / sweepUntilSettled）', () {
    Future<int> seedUnscraped() async {
      final int sourceId = await addSource('D:/A');
      await addVideo(
        'movie-a',
        'D:/A/Unscraped Movie (2020).mkv',
        sourceId,
        title: 'Unscraped Movie',
      );
      return sourceId;
    }

    VideoLibraryScrapeSweep build(
      VideoSourceScrapeTaskController on, {
      bool Function()? isEnabled,
      VideoScrapeSweepLedger? ledger,
    }) {
      final VideoLibraryScrapeSweep service = VideoLibraryScrapeSweep(
        database: db,
        memberExists: _allMembersPresent,
        controller: on,
        isEnabled: isEnabled,
        ledger: ledger,
      );
      addTearDown(service.dispose);
      return service;
    }

    test('发了批次并跑完 → completed，带这一批的报告；再来一轮没有可刮的 → nothingToDo', () async {
      await seedUnscraped();
      final VideoLibraryScrapeSweep service = build(controller);

      final VideoScrapeSweepRound first = await service.sweepRound();
      expect(first.status, VideoScrapeSweepStatus.completed);
      expect(first.report, isNotNull);
      expect(first.pendingAtPlan, hasLength(1));
      expect(first.fulfilment, isNull);
      expect(runner.runScopes, <String>['sweep']);

      final VideoScrapeSweepRound second = await service.sweepUntilSettled();
      expect(second.status, VideoScrapeSweepStatus.nothingToDo);
      expect(second.report, isNull);
      expect(runner.runScopes, hasLength(1), reason: '试过的作品不再发批次');
    });

    test('总闸关着 → disabled，不发批次，清单照常算', () async {
      await seedUnscraped();
      final VideoScrapeSweepRound round = await build(
        controller,
        isEnabled: () => false,
      ).sweepUntilSettled();
      expect(round.status, VideoScrapeSweepStatus.disabled);
      expect(round.pendingAtPlan, hasLength(1));
      expect(runner.sourceIds, isEmpty);
    });

    test('批次抛错 → failed 带原因，不抛给调用方', () async {
      await seedUnscraped();
      final VideoSourceScrapeTaskController throwing =
          VideoSourceScrapeTaskController(_ThrowingRunner());
      addTearDown(throwing.dispose);
      final EngineLogSink previous = engineLog;
      engineLog = _RecordingEngineLog();
      addTearDown(() => engineLog = previous);

      final VideoScrapeSweepRound round = await build(
        throwing,
      ).sweepUntilSettled();
      expect(round.status, VideoScrapeSweepStatus.failed);
      expect('${round.error}', contains('batch exploded'));
      expect(round.report, isNull);
    });

    test('批次被取消 → cancelled', () async {
      await seedUnscraped();
      final _CancellableRunner cancellable = _CancellableRunner();
      final VideoSourceScrapeTaskController on =
          VideoSourceScrapeTaskController(cancellable);
      addTearDown(on.dispose);
      final Future<VideoScrapeSweepRound> round = build(on).sweepUntilSettled();
      await cancellable.started.future;
      on.cancel();
      cancellable.release.complete();
      expect((await round).status, VideoScrapeSweepStatus.cancelled);
    });

    test('已有批次在跑：本轮是 deferred；sweepUntilSettled 等到兑现的那一轮真的跑完才返回', () async {
      final int sourceId = await seedUnscraped();
      final _BlockingRunner blocking = _BlockingRunner();
      final VideoSourceScrapeTaskController busy =
          VideoSourceScrapeTaskController(blocking);
      addTearDown(busy.dispose);
      final VideoLibraryScrapeSweep service = build(busy);
      final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;
      final Future<SourceScrapeReport> foreign = busy.scrapeSource(source);

      final VideoScrapeSweepRound blocked = await service.sweepRound();
      expect(blocked.status, VideoScrapeSweepStatus.deferred);
      expect(blocked.fulfilment, isNotNull);

      bool settled = false;
      final Future<VideoScrapeSweepRound> waiting = service
          .sweepUntilSettled()
          .whenComplete(() => settled = true);
      await pumpEventQueue();
      expect(settled, isFalse, reason: '别人的批次还在跑，这次请求的那一轮还没发生');
      expect(blocking.plannedTitles, hasLength(1));

      blocking.release.complete();
      await foreign;
      final VideoScrapeSweepRound round = await waiting;
      expect(round.status, VideoScrapeSweepStatus.completed);
      expect(round.report, isNotNull);
      expect(blocking.plannedTitles.last, <String>['Unscraped Movie']);
      // 两次被挡下的请求由同一轮兑现。
      expect(identical(await blocked.fulfilment, round), isTrue);
    });

    test('等兑现期间调度器被释放 → cancelled，不会一直挂着', () async {
      final int sourceId = await seedUnscraped();
      final _BlockingRunner blocking = _BlockingRunner();
      final VideoSourceScrapeTaskController busy =
          VideoSourceScrapeTaskController(blocking);
      addTearDown(busy.dispose);
      final VideoLibraryScrapeSweep service = build(busy);
      final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;
      final Future<SourceScrapeReport> foreign = busy.scrapeSource(source);

      final Future<VideoScrapeSweepRound> waiting = service.sweepUntilSettled();
      await pumpEventQueue();
      service.dispose();
      expect((await waiting).status, VideoScrapeSweepStatus.cancelled);

      blocking.release.complete();
      await foreign;
      await pumpEventQueue();
      expect(blocking.plannedTitles, hasLength(1), reason: '释放后不再发批次');
    });

    test('调度器释放之后再被挡下 → 直接 cancelled，不登记一个再没人兑现的等待', () async {
      final int sourceId = await seedUnscraped();
      final _BlockingRunner blocking = _BlockingRunner();
      final VideoSourceScrapeTaskController busy =
          VideoSourceScrapeTaskController(blocking);
      addTearDown(busy.dispose);
      final VideoLibraryScrapeSweep service = build(busy);
      final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;
      final Future<SourceScrapeReport> foreign = busy.scrapeSource(source);
      service.dispose();

      // 释放后控制器仍忙：以前这里会新建一个 fulfilment，[sweepUntilSettled]
      // 永远等不到它。
      final VideoScrapeSweepRound round = await service
          .sweepUntilSettled()
          .timeout(const Duration(seconds: 5));
      expect(round.status, VideoScrapeSweepStatus.cancelled);
      expect(round.fulfilment, isNull);

      blocking.release.complete();
      await foreign;
      await pumpEventQueue();
      expect(blocking.plannedTitles, hasLength(1), reason: '释放后不再发批次');
    });

    test('记账落盘期间别处起了批次：本轮提交的仍是自己的那一批（判忙到提交之间不让出）', () async {
      final int sourceId = await seedUnscraped();
      final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;
      final _SaveHookLedger ledger = _SaveHookLedger();
      final VideoLibraryScrapeSweep service = build(controller, ledger: ledger);
      Future<SourceScrapeReport>? foreign;
      ledger.onSave = () {
        foreign ??= controller.scrapeSource(source);
      };

      final VideoScrapeSweepRound round = await service.sweepRound();
      await foreign;
      expect(round.status, VideoScrapeSweepStatus.completed);
      expect(runner.runScopes.first, 'sweep', reason: '先跑的是补刮自己的批次，报告也是它的');
      expect(runner.plannedTitles.first, <String>['Unscraped Movie']);
    });
  });
}

/// 开跑后等放行，放行时若已被取消就按取消收场（与协调器在阶段边界查取消同形）。
class _CancellableRunner implements VideoSourceScrapeRunner {
  final Completer<void> started = Completer<void>();
  final Completer<void> release = Completer<void>();

  @override
  Future<SourceScrapeReport> scrapeSource(
    SourceLibraryRow source, {
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
    VideoSourceScrapeConfirmationCallback? onConfirmation,
    VideoSourceScrapeBatchContext? batchContext,
    List<VideoSourceScrapeWork>? plannedWorks,
    String runScope = 'source',
  }) async {
    started.complete();
    await release.future;
    cancellationToken.throwIfCancelled();
    return SourceScrapeReport(sourceIds: <int>[source.id]);
  }
}

/// 每次落盘前回调一次的内存账本。
class _SaveHookLedger extends VideoScrapeSweepLedger {
  void Function()? onSave;

  @override
  Future<void> save({required DateTime now, required Duration refreshWindow}) {
    onSave?.call();
    return super.save(now: now, refreshWindow: refreshWindow);
  }
}
