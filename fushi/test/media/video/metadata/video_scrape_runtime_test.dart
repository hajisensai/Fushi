import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/metadata/video_library_scrape_sweep.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_ai_identity.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_pending_note.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_sweep_ledger.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/video/metadata/video_scrape_runtime.dart';

/// 未指派 AI 的顾问：协调器完全不问它。
class _NoAi implements AiVideoIdentityAdvisor {
  @override
  String? get capabilityKey => null;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不应调用 ${invocation.memberName}');
}

/// 只记收到了什么、按给定的报告回答的协调器；[gates] 里有的作品等放行才结束。
class _FakeCoordinator implements VideoSourceScrapeCoordinator {
  /// 按身份重刮收到的作品名。
  final List<String> manual = <String>[];

  /// 批次收到的「runScope: 作品名」。
  final List<String> batches = <String>[];
  final Map<String, Completer<void>> gates = <String, Completer<void>>{};
  SourceScrapeReport manualReport = const SourceScrapeReport(
    sourceIds: <int>[1],
    totalWorks: 1,
    succeededWorks: 1,
  );
  SourceScrapeReport batchReport = const SourceScrapeReport(
    sourceIds: <int>[1],
    totalWorks: 1,
    succeededWorks: 1,
  );

  @override
  Future<SourceScrapeReport> rescrapeWorkWithLookup({
    required SourceLibraryRow source,
    required String workTitle,
    String? workStableKey,
    required VideoMetadataLookup lookup,
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
  }) async {
    manual.add(workTitle);
    await gates[workTitle]?.future;
    return manualReport;
  }

  @override
  Future<SourceScrapeReport> scrapeSource(
    SourceLibraryRow source, {
    required VideoSourceScrapeCancellationToken cancellationToken,
    required VideoSourceScrapeProgressCallback onProgress,
    VideoSourceScrapeConfirmationCallback? onConfirmation,
    VideoSourceScrapeBatchContext? batchContext,
    List<VideoSourceScrapeWork>? plannedWorks,
    Map<String, VideoMetadataLookup> confirmedLookups =
        const <String, VideoMetadataLookup>{},
    String runScope = 'source',
  }) async {
    final Iterable<String> titles = plannedWorks!.map(
      (VideoSourceScrapeWork work) => work.title,
    );
    batches.add('$runScope: ${titles.join(', ')}');
    return batchReport;
  }

  @override
  Future<void> markActiveRunInterrupted() async {}

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不应调用 ${invocation.memberName}');
}

/// HomePage 私有刮削状态搬到 [VideoScrapeRuntime] 后的生命周期契约：惰性建、
/// 按配置指纹重建、补刮调度器跟随控制器、关停后可重建。
void main() {
  late FushiDatabase db;
  late VideoSourceScrapeGlobalConfig config;
  late int taskChanges;
  late int libraryChanges;
  late VideoScrapeRuntime runtime;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    config = const VideoSourceScrapeGlobalConfig();
    taskChanges = 0;
    libraryChanges = 0;
    runtime = VideoScrapeRuntime(
      database: () => db,
      readConfig: () => config,
      createAiIdentityAdvisor: _NoAi.new,
      isAutoBackfillEnabled: () => true,
      createLedger: VideoScrapeSweepLedger.new,
      onTaskChanged: () => taskChanges++,
      onLibraryChanged: () => libraryChanges++,
    );
  });

  tearDown(() async {
    runtime.shutdown();
    await db.close();
  });

  test('惰性构建：没人要过时 currentController 为 null，之后复用同一个', () {
    expect(runtime.currentController, isNull);
    final VideoSourceScrapeTaskController first = runtime.controller;
    expect(runtime.currentController, same(first));
    expect(runtime.controller, same(first));
    final VideoLibraryScrapeSweep sweep = runtime.sweep;
    expect(runtime.sweep, same(sweep));
    expect(runtime.controller, same(first), reason: '读 sweep 不应重建控制器');
  });

  test('配置指纹变了（且不忙）才重建控制器与补刮调度器', () {
    final VideoSourceScrapeTaskController first = runtime.controller;
    final VideoLibraryScrapeSweep firstSweep = runtime.sweep;

    config = const VideoSourceScrapeGlobalConfig();
    expect(runtime.controller, same(first), reason: '同一份配置不重建');

    config = const VideoSourceScrapeGlobalConfig(tmdbApiKey: 'changed');
    final VideoSourceScrapeTaskController second = runtime.controller;
    expect(second, isNot(same(first)));
    expect(runtime.sweep, isNot(same(firstSweep)), reason: '补刮器跟随控制器重建');
  });

  test('任务监听跟着控制器走：重建后挂在新控制器上', () async {
    runtime.controller;
    config = const VideoSourceScrapeGlobalConfig(tmdbApiKey: 'changed');
    final VideoSourceScrapeTaskController second = runtime.controller;
    taskChanges = 0;
    // 来源扫描开始 / 结束各通知一次。
    await second.runSourceScan<void>(1, () async {});
    expect(taskChanges, 2);
  });

  test('shutdown 清空当前控制器，再取时按当前配置重建', () {
    final VideoSourceScrapeTaskController first = runtime.controller;
    runtime.shutdown();
    expect(runtime.currentController, isNull);
    final VideoSourceScrapeTaskController again = runtime.controller;
    expect(again, isNot(same(first)));
  });

  test('observe：成功结束通知库变更并原样返回结果', () async {
    const SourceScrapeReport report = SourceScrapeReport(
      sourceIds: <int>[1],
      totalWorks: 1,
      succeededWorks: 1,
    );
    final SourceScrapeReport result = await runtime.observe(
      Future<SourceScrapeReport>.value(report),
    );
    await Future<void>.delayed(Duration.zero);
    expect(result, same(report));
    expect(libraryChanges, 1);
  });

  group('目录季号变了之后重刮', () {
    late Directory directory;
    late int sourceId;
    late _FakeCoordinator coordinator;
    late VideoScrapeRuntime scraper;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('scrape-runtime-');
      sourceId = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Source',
          mediaKind: 'video',
          rootPath: directory.path,
          createdAt: 1,
        ),
      );
      coordinator = _FakeCoordinator();
      scraper = VideoScrapeRuntime(
        database: () => db,
        readConfig: () => config,
        createAiIdentityAdvisor: _NoAi.new,
        isAutoBackfillEnabled: () => false,
        createLedger: VideoScrapeSweepLedger.new,
        createCoordinator: (_, _) => coordinator,
      );
    });

    tearDown(() async {
      scraper.shutdown();
      await directory.delete(recursive: true);
    });

    /// 一部两集的剧；[provider] 非空时已按它认出过。返回第 1 集的 bookUid。
    Future<String> addShow(String title, {String? provider}) async {
      final int collectionId = await db.createMediaCollection(
        title,
        collectionType: 'playlist',
      );
      for (int e = 1; e <= 2; e++) {
        final File file = File(
          p.join(directory.path, title, '$title - 0$e.mkv'),
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(<int>[0]);
        await db.upsertVideoBook(
          VideoBooksCompanion(
            bookUid: Value<String>('$title-$e'),
            title: Value<String>(title),
            videoPath: Value<StoredPath?>(rootRegistry.toStored(file.path)),
            sourceId: Value<int?>(sourceId),
          ),
        );
        await db.addToCollection(collectionId, MediaKind.video, '$title-$e');
      }
      if (provider != null) {
        final int workId = await db.upsertVideoMetadataWork(
          VideoMetadataWorksCompanion.insert(
            collectionId: Value<int?>(collectionId),
            mediaType: 'tv',
            title: title,
            updatedAt: 1,
          ),
        );
        await db.replaceVideoMetadataProviderIdentities(
          workId: workId,
          identities: <VideoMetadataProviderIdentitiesCompanion>[
            VideoMetadataProviderIdentitiesCompanion.insert(
              identityKey: 'work:$workId:$provider',
              provider: provider,
              externalId: '7$collectionId',
              isPrimary: const Value<bool>(true),
              updatedAt: 1,
            ),
          ],
        );
      }
      return '$title-1';
    }

    SourceScrapeIssue issue(VideoScrapePendingCause cause) => SourceScrapeIssue(
      workTitle: 'w',
      message: encodeVideoScrapePendingNote(
        VideoScrapePendingNote(
          cause: cause,
          aiOutcome: VideoScrapeAiOutcome.notAsked,
          candidateCount: 0,
          workKeys: const <String>['book:w'],
          reason: cause.name,
        ),
      ),
    );

    test('认出过的：报告里有失败或待确认就是没更新，取消的不算失败', () async {
      final String uid = await addShow('Known', provider: 'tmdb');
      for (final (SourceScrapeReport report, bool ok)
          in <(SourceScrapeReport, bool)>[
            (coordinator.manualReport, true),
            (
              SourceScrapeReport(
                sourceIds: const <int>[1],
                totalWorks: 1,
                failedWorks: 1,
                errors: <SourceScrapeIssue>[
                  issue(VideoScrapePendingCause.providerUnavailable),
                ],
              ),
              false,
            ),
            (
              SourceScrapeReport(
                sourceIds: const <int>[1],
                totalWorks: 1,
                failedWorks: 1,
                errors: <SourceScrapeIssue>[
                  issue(VideoScrapePendingCause.notFound),
                ],
              ),
              false,
            ),
            (
              const SourceScrapeReport(
                sourceIds: <int>[1],
                totalWorks: 1,
                pendingConfirmations: 1,
              ),
              false,
            ),
            (
              const SourceScrapeReport(sourceIds: <int>[1], cancelled: true),
              true,
            ),
          ]) {
        coordinator.manualReport = report;
        expect(
          await scraper.rescrapeForSeasonChange(<String>{uid}),
          ok,
          reason: encodeSourceScrapeReport(report),
        );
      }
      expect(coordinator.manual, hasLength(5));
      expect(coordinator.batches, isEmpty);
    });

    test('没认出过的：再试一次仍查无 / 待确认不算失败，资料源不可用才算', () async {
      final String uid = await addShow('Unknown');
      for (final (VideoScrapePendingCause cause, bool ok)
          in <(VideoScrapePendingCause, bool)>[
            (VideoScrapePendingCause.notFound, true),
            (VideoScrapePendingCause.providerUnavailable, false),
          ]) {
        coordinator.batchReport = SourceScrapeReport(
          sourceIds: const <int>[1],
          totalWorks: 2,
          failedWorks: 1,
          pendingConfirmations: 1,
          errors: <SourceScrapeIssue>[issue(cause)],
        );
        expect(
          await scraper.rescrapeForSeasonChange(<String>{uid}),
          ok,
          reason: cause.name,
        );
      }
      expect(coordinator.manual, isEmpty);
      expect(coordinator.batches, hasLength(2));
    });

    test('前面排着别的作品：没认出过的排在后面刮，结果来自自己那一批', () async {
      final String a = await addShow('A', provider: 'tmdb');
      final String b = await addShow('B', provider: 'tmdb');
      final String unknown = await addShow('Unknown');
      coordinator.gates['A'] = Completer<void>();
      coordinator.gates['B'] = Completer<void>();
      coordinator.batchReport = SourceScrapeReport(
        sourceIds: const <int>[1],
        totalWorks: 1,
        failedWorks: 1,
        errors: <SourceScrapeIssue>[
          issue(VideoScrapePendingCause.providerUnavailable),
        ],
      );
      final Future<bool> identified = scraper.rescrapeForSeasonChange(<String>{
        a,
        b,
      });
      while (coordinator.manual.isEmpty) {
        await pumpEventQueue();
      }
      final Future<bool> unidentified = scraper.rescrapeForSeasonChange(
        <String>{unknown},
      );
      // 本地重建完才会排上队；多让几轮事件循环，确保它在 A 结束之前就排好。
      await pumpEventQueue(times: 200);
      coordinator.gates['A']!.complete();
      await pumpEventQueue();
      expect(coordinator.manual, <String>['A', 'B']);
      expect(coordinator.batches, isEmpty);
      coordinator.gates['B']!.complete();
      expect(await identified, isTrue);
      expect(await unidentified, isFalse, reason: '取自自己那一批');
      expect(coordinator.batches, <String>['sweep: Unknown']);
    });

    test('排队时整批取消：不再刮，也不算失败', () async {
      final String a = await addShow('A', provider: 'tmdb');
      final String unknown = await addShow('Unknown');
      coordinator.gates['A'] = Completer<void>();
      final Future<bool> identified = scraper.rescrapeForSeasonChange(<String>{
        a,
      });
      while (coordinator.manual.isEmpty) {
        await pumpEventQueue();
      }
      final Future<bool> unidentified = scraper.rescrapeForSeasonChange(
        <String>{unknown},
      );
      await pumpEventQueue(times: 200);
      scraper.controller.cancel();
      coordinator.gates['A']!.complete();
      expect(await unidentified, isTrue);
      expect(await identified, isTrue);
      expect(coordinator.batches, isEmpty);
    });
  });
}
