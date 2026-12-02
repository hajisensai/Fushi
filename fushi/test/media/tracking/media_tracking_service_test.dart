import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/tracking/bangumi_api_client.dart';
import 'package:fushi_engine/media/tracking/media_tracking_repository.dart';
import 'package:fushi_engine/media/tracking/media_tracking_service.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart';

import '../../helpers/video_progress_seed.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';

class _FakeBangumiApi implements BangumiTrackingApi {
  BangumiUserCollection? collection;
  List<BangumiEpisode> episodes = const <BangumiEpisode>[];
  BangumiSubject subject = const BangumiSubject(
    id: 88,
    type: 1,
    name: 'Remote book',
    nameCn: '',
    platform: '书籍',
    episodeCount: 0,
    volumeCount: 0,
  );
  Exception? error;
  final List<Map<String, dynamic>> creates = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> patches = <Map<String, dynamic>>[];
  final List<int> createSubjectIds = <int>[];
  final List<int> patchSubjectIds = <int>[];
  final List<List<int>> episodePatches = <List<int>>[];
  List<BangumiSubject> searchResults = const <BangumiSubject>[];
  List<BangumiWatchedItem> watched = const <BangumiWatchedItem>[];
  final List<({String keyword, int subjectType})> searches =
      <({String keyword, int subjectType})>[];

  void _throwIfNeeded() {
    final Exception? value = error;
    if (value != null) throw value;
  }

  @override
  Future<BangumiUser> getMe() async {
    _throwIfNeeded();
    return const BangumiUser(username: 'alice', nickname: 'Alice');
  }

  @override
  Future<List<BangumiWatchedItem>> getWatchedAnime(String username) async {
    _throwIfNeeded();
    expect(username, 'alice');
    return watched;
  }

  @override
  Future<List<BangumiSubject>> searchSubjects({
    required String keyword,
    required int subjectType,
  }) async {
    searches.add((keyword: keyword, subjectType: subjectType));
    _throwIfNeeded();
    return searchResults;
  }

  @override
  Future<BangumiSubject> getSubject(int subjectId) async {
    _throwIfNeeded();
    return subject;
  }

  @override
  Future<BangumiUserCollection?> getCollection(
    String username,
    int subjectId,
  ) async {
    _throwIfNeeded();
    expect(username, 'alice');
    return collection;
  }

  @override
  Future<void> createCollection(
    int subjectId, {
    required Map<String, dynamic> payload,
  }) async {
    _throwIfNeeded();
    createSubjectIds.add(subjectId);
    creates.add(payload);
  }

  @override
  Future<void> patchCollection(
    int subjectId, {
    required Map<String, dynamic> payload,
  }) async {
    _throwIfNeeded();
    patchSubjectIds.add(subjectId);
    patches.add(payload);
  }

  @override
  Future<List<BangumiEpisode>> getMainEpisodes(int subjectId) async {
    _throwIfNeeded();
    return episodes;
  }

  @override
  Future<void> markEpisodesDone(int subjectId, List<int> episodeIds) async {
    _throwIfNeeded();
    episodePatches.add(episodeIds);
  }

  @override
  void close() {}
}

/// 可手动触发的假重试定时器（BUG-1647），用于确定性断言退避重试的调度。
class _FakeRetryTimer implements Timer {
  _FakeRetryTimer(this.delay, this.callback);

  final Duration delay;
  final void Function() callback;
  bool cancelled = false;

  @override
  void cancel() => cancelled = true;

  @override
  bool get isActive => !cancelled;

  @override
  int get tick => 0;
}

void main() {
  late FushiDatabase db;
  late PreferencesRepository preferences;
  late MediaTrackingRepository repository;
  late _FakeBangumiApi api;
  late MediaTrackingService service;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    preferences = PreferencesRepository(db);
    await preferences.loadFromDb();
    await preferences.setPref(kBangumiAccessTokenPref, 'token');
    repository = MediaTrackingRepository(db);
    api = _FakeBangumiApi();
    service = MediaTrackingService(
      repository: repository,
      preferences: preferences,
      userAgent: 'test-agent',
      apiFactory: (_) => api,
    );
  });

  tearDown(() async {
    // BUG-1647：同步失败会挂真实的退避重试定时器；不取消的话它会在库关闭后
    // 触发并在已关闭的 db 上跑同步，把无关测试炸成随机红。
    service.dispose();
    preferences.dispose();
    await db.close();
  });

  test('账号入口直接读取 Bangumi 全量看过，不从本地映射反推', () async {
    api.watched = const <BangumiWatchedItem>[
      BangumiWatchedItem(
        subject: BangumiSubject(
          id: 42,
          type: 2,
          name: 'Old anime',
          nameCn: '以前看过的番剧',
          platform: 'TV',
          episodeCount: 12,
          volumeCount: 0,
        ),
        episodeProgress: 12,
        updatedAt: null,
      ),
    ];

    final List<TrackingWatchedItem> watched = await service.loadWatchedAnime();

    expect(await repository.listMappings(), isEmpty);
    expect(watched.single.name, '以前看过的番剧');
    expect(watched.single.subjectId, 42);
    expect(watched.single.progress, 12);
  });

  test(
    'anime sync creates doing collection and marks all episodes to progress',
    () async {
      await repository.saveMapping(
        mediaType: TrackingMediaType.videoCollection,
        mediaKey: '8',
        mediaTitle: 'Anime',
        kind: TrackingKind.anime,
        subjectId: 88,
        subjectName: 'Remote anime',
        progressMode: TrackingProgressMode.episode,
        progressOffset: 1,
      );
      await repository.enqueueProgress(
        mediaType: TrackingMediaType.videoCollection,
        mediaKey: '8',
        localProgress: 1,
        completed: false,
      );
      api.episodes = const <BangumiEpisode>[
        BangumiEpisode(id: 11, type: 0, sort: 1),
        BangumiEpisode(id: 12, type: 0, sort: 2),
        BangumiEpisode(id: 13, type: 0, sort: 3),
      ];

      final MediaTrackingSyncResult result = await service.syncNow();

      expect(result.succeeded, 1);
      expect(api.creates.single, <String, dynamic>{'type': 3});
      expect(api.episodePatches.single, <int>[11, 12]);
      expect(await repository.pendingCount(), 0);
    },
  );

  test(
    'finishing a partial local playlist does not mark a longer subject done',
    () async {
      await repository.saveMapping(
        mediaType: TrackingMediaType.videoCollection,
        mediaKey: '8',
        mediaTitle: 'Partial anime',
        kind: TrackingKind.anime,
        subjectId: 88,
        subjectName: 'Long remote anime',
        progressMode: TrackingProgressMode.episode,
        progressOffset: 1,
      );
      await repository.enqueueProgress(
        mediaType: TrackingMediaType.videoCollection,
        mediaKey: '8',
        localProgress: 1,
        completed: true,
      );
      api.collection = const BangumiUserCollection(
        type: 3,
        episodeProgress: 0,
        volumeProgress: 0,
      );
      api.episodes = const <BangumiEpisode>[
        BangumiEpisode(id: 11, type: 0, sort: 1),
        BangumiEpisode(id: 12, type: 0, sort: 2),
        BangumiEpisode(id: 13, type: 0, sort: 3),
      ];

      await service.syncNow();

      expect(api.episodePatches.single, <int>[11, 12]);
      expect(api.patches, isEmpty);
    },
  );

  test('watching a partial subject promotes wish to doing', () async {
    await repository.saveMapping(
      mediaType: TrackingMediaType.video,
      mediaKey: 'episode-2',
      mediaTitle: 'Anime episode 2',
      kind: TrackingKind.anime,
      subjectId: 88,
      subjectName: 'Remote anime',
      progressMode: TrackingProgressMode.episode,
      progressOffset: 2,
    );
    await repository.enqueueProgress(
      mediaType: TrackingMediaType.video,
      mediaKey: 'episode-2',
      localProgress: 0,
      completed: false,
    );
    api.collection = const BangumiUserCollection(
      type: 1,
      episodeProgress: 0,
      volumeProgress: 0,
    );
    api.episodes = const <BangumiEpisode>[
      BangumiEpisode(id: 11, type: 0, sort: 1),
      BangumiEpisode(id: 12, type: 0, sort: 2),
      BangumiEpisode(id: 13, type: 0, sort: 3),
    ];

    await service.syncNow();

    expect(api.episodePatches.single, <int>[11, 12]);
    expect(api.patches.single, <String, dynamic>{'type': 3});
  });

  test('reaching the last subject episode promotes doing to watched', () async {
    await repository.saveMapping(
      mediaType: TrackingMediaType.video,
      mediaKey: 'last-episode',
      mediaTitle: 'Anime last episode',
      kind: TrackingKind.anime,
      subjectId: 88,
      subjectName: 'Remote anime',
      progressMode: TrackingProgressMode.episode,
      progressOffset: 3,
    );
    await repository.enqueueProgress(
      mediaType: TrackingMediaType.video,
      mediaKey: 'last-episode',
      localProgress: 0,
      completed: false,
    );
    api.collection = const BangumiUserCollection(
      type: 3,
      episodeProgress: 2,
      volumeProgress: 0,
    );
    api.episodes = const <BangumiEpisode>[
      BangumiEpisode(id: 11, type: 0, sort: 1),
      BangumiEpisode(id: 12, type: 0, sort: 2),
      BangumiEpisode(id: 13, type: 0, sort: 3),
    ];

    await service.syncNow();

    expect(api.episodePatches.single, <int>[11, 12, 13]);
    expect(api.patches.single, <String, dynamic>{'type': 2});
  });

  test(
    'rewatching an earlier episode never downgrades watched to doing',
    () async {
      await repository.saveMapping(
        mediaType: TrackingMediaType.video,
        mediaKey: 'episode-2',
        mediaTitle: 'Anime episode 2',
        kind: TrackingKind.anime,
        subjectId: 88,
        subjectName: 'Remote anime',
        progressMode: TrackingProgressMode.episode,
        progressOffset: 2,
      );
      await repository.enqueueProgress(
        mediaType: TrackingMediaType.video,
        mediaKey: 'episode-2',
        localProgress: 0,
        completed: false,
      );
      api.collection = const BangumiUserCollection(
        type: 2,
        episodeProgress: 3,
        volumeProgress: 0,
      );
      api.episodes = const <BangumiEpisode>[
        BangumiEpisode(id: 11, type: 0, sort: 1),
        BangumiEpisode(id: 12, type: 0, sort: 2),
        BangumiEpisode(id: 13, type: 0, sort: 3),
      ];

      await service.syncNow();

      expect(api.episodePatches.single, <int>[11, 12]);
      expect(api.patches, isEmpty);
    },
  );

  test(
    'sync repairs a completed legacy video whose outbox was already empty',
    () async {
      final DateTime completedAt = DateTime.fromMillisecondsSinceEpoch(2000);
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'legacy-episode-2',
          title: 'Legacy anime 02',
          videoPath: rootRegistry.toStored(r'C:\Anime\Legacy\02.mkv'),
        ),
      );
      await seedVideoProgress(db, 'legacy-episode-2', completedAt: completedAt);
      await repository.saveMapping(
        mediaType: TrackingMediaType.video,
        mediaKey: 'legacy-episode-2',
        mediaTitle: 'Legacy anime 02',
        kind: TrackingKind.anime,
        subjectId: 88,
        subjectName: 'Remote anime',
        progressMode: TrackingProgressMode.episode,
        progressOffset: 2,
      );
      expect(await repository.pendingCount(), 0);
      api.collection = const BangumiUserCollection(
        type: 1,
        episodeProgress: 0,
        volumeProgress: 0,
      );
      api.episodes = const <BangumiEpisode>[
        BangumiEpisode(id: 11, type: 0, sort: 1),
        BangumiEpisode(id: 12, type: 0, sort: 2),
        BangumiEpisode(id: 13, type: 0, sort: 3),
      ];

      final MediaTrackingSyncResult result = await service.syncNow();

      expect(result.succeeded, 1);
      expect(api.episodePatches.single, <int>[11, 12]);
      expect(api.patches.single, <String, dynamic>{'type': 3});
      expect(await repository.pendingCount(), 0);
      expect(
        preferences.getPref(
          kVideoTrackingReconcileWatermarkPref,
          defaultValue: 0,
        ),
        isNonZero,
      );
    },
  );

  test(
    'completed collection reconciliation uses its highest completed member',
    () async {
      final int collectionId = await db.createMediaCollection(
        'Legacy playlist',
      );
      for (int index = 0; index < 3; index++) {
        final String uid = 'legacy-collection-$index';
        await db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: uid,
            title: 'Episode ${index + 1}',
            videoPath: rootRegistry.toStored(
              'C:/Anime/Legacy/${index + 1}.mkv',
            ),
          ),
        );
        if (index < 2) {
          await seedVideoProgress(
            db,
            uid,
            completedAt: DateTime.fromMillisecondsSinceEpoch(3000 + index),
          );
        }
        await db.addToCollection(collectionId, MediaKind.video, uid);
      }
      await repository.saveMapping(
        mediaType: TrackingMediaType.videoCollection,
        mediaKey: '$collectionId',
        mediaTitle: 'Legacy playlist',
        kind: TrackingKind.anime,
        subjectId: 88,
        subjectName: 'Remote anime',
        progressMode: TrackingProgressMode.episode,
        progressOffset: 1,
      );
      api.collection = const BangumiUserCollection(
        type: 1,
        episodeProgress: 0,
        volumeProgress: 0,
      );
      api.episodes = const <BangumiEpisode>[
        BangumiEpisode(id: 11, type: 0, sort: 1),
        BangumiEpisode(id: 12, type: 0, sort: 2),
        BangumiEpisode(id: 13, type: 0, sort: 3),
      ];

      await service.syncNow();

      expect(api.episodePatches.single, <int>[11, 12]);
      expect(api.patches.single, <String, dynamic>{'type': 3});
    },
  );

  test(
    'episode progress uses subject-local order when Bangumi sort starts later',
    () async {
      await repository.saveMapping(
        mediaType: TrackingMediaType.video,
        mediaKey: 'episode-2',
        mediaTitle: 'Split cour episode 2',
        kind: TrackingKind.anime,
        subjectId: 88,
        subjectName: 'Split cour',
        progressMode: TrackingProgressMode.episode,
        progressOffset: 2,
      );
      await repository.enqueueProgress(
        mediaType: TrackingMediaType.video,
        mediaKey: 'episode-2',
        localProgress: 0,
        completed: false,
      );
      api.episodes = const <BangumiEpisode>[
        BangumiEpisode(id: 51, type: 0, sort: 51),
        BangumiEpisode(id: 52, type: 0, sort: 52),
        BangumiEpisode(id: 53, type: 0, sort: 53),
      ];

      final MediaTrackingSyncResult result = await service.syncNow();

      expect(result.succeeded, 1);
      expect(api.episodePatches.single, <int>[51, 52]);
      expect(await repository.pendingCount(), 0);
    },
  );

  test('book sync never regresses remote progress and can mark done', () async {
    await repository.saveMapping(
      mediaType: TrackingMediaType.book,
      mediaKey: 'book',
      mediaTitle: 'Book',
      kind: TrackingKind.novel,
      subjectId: 7,
      subjectName: 'Remote book',
      progressMode: TrackingProgressMode.chapter,
      progressOffset: 0,
    );
    await repository.enqueueProgress(
      mediaType: TrackingMediaType.book,
      mediaKey: 'book',
      localProgress: 5,
      completed: true,
    );
    api.collection = const BangumiUserCollection(
      type: 3,
      episodeProgress: 7,
      volumeProgress: 0,
    );

    await service.syncNow();

    expect(api.patches.single, <String, dynamic>{'type': 2});
    expect(api.patches.single, isNot(contains('ep_status')));
  });

  test(
    'starting a novel promotes wish to reading before chapter one ends',
    () async {
      await repository.saveMapping(
        mediaType: TrackingMediaType.book,
        mediaKey: 'novel',
        mediaTitle: 'Novel',
        kind: TrackingKind.novel,
        subjectId: 88,
        subjectName: 'Remote novel',
        progressMode: TrackingProgressMode.chapter,
        progressOffset: 0,
      );
      await repository.enqueueProgress(
        mediaType: TrackingMediaType.book,
        mediaKey: 'novel',
        localProgress: 0,
        completed: false,
      );
      api.collection = const BangumiUserCollection(
        type: 1,
        episodeProgress: 0,
        volumeProgress: 0,
      );

      await service.syncNow();

      expect(api.patches.single, <String, dynamic>{'type': 3});
    },
  );

  test(
    'partial novel progress never downgrades an already read collection',
    () async {
      await repository.saveMapping(
        mediaType: TrackingMediaType.book,
        mediaKey: 'read-novel',
        mediaTitle: 'Read novel',
        kind: TrackingKind.novel,
        subjectId: 88,
        subjectName: 'Remote novel',
        progressMode: TrackingProgressMode.chapter,
        progressOffset: 0,
      );
      await repository.enqueueProgress(
        mediaType: TrackingMediaType.book,
        mediaKey: 'read-novel',
        localProgress: 2,
        completed: false,
      );
      api.collection = const BangumiUserCollection(
        type: 2,
        episodeProgress: 0,
        volumeProgress: 0,
      );

      await service.syncNow();

      expect(api.patches.single, <String, dynamic>{'ep_status': 2});
      expect(api.patches.single, isNot(contains('type')));
    },
  );

  test('finishing one volume keeps a longer book subject in reading', () async {
    await repository.saveMapping(
      mediaType: TrackingMediaType.book,
      mediaKey: 'volume-2',
      mediaTitle: 'Novel volume 2',
      kind: TrackingKind.novel,
      subjectId: 88,
      subjectName: 'Remote novel series',
      progressMode: TrackingProgressMode.volume,
      progressOffset: 2,
    );
    await repository.enqueueProgress(
      mediaType: TrackingMediaType.book,
      mediaKey: 'volume-2',
      localProgress: 0,
      completed: true,
    );
    api.subject = const BangumiSubject(
      id: 88,
      type: 1,
      name: 'Remote novel series',
      nameCn: '',
      platform: '书籍',
      episodeCount: 0,
      volumeCount: 3,
    );
    api.collection = const BangumiUserCollection(
      type: 1,
      episodeProgress: 0,
      volumeProgress: 0,
    );

    await service.syncNow();

    expect(api.patches.single, <String, dynamic>{'vol_status': 2, 'type': 3});
  });

  test('finishing the last remote volume promotes reading to read', () async {
    await repository.saveMapping(
      mediaType: TrackingMediaType.book,
      mediaKey: 'volume-3',
      mediaTitle: 'Novel volume 3',
      kind: TrackingKind.novel,
      subjectId: 88,
      subjectName: 'Remote novel series',
      progressMode: TrackingProgressMode.volume,
      progressOffset: 3,
    );
    await repository.enqueueProgress(
      mediaType: TrackingMediaType.book,
      mediaKey: 'volume-3',
      localProgress: 0,
      completed: true,
    );
    api.subject = const BangumiSubject(
      id: 88,
      type: 1,
      name: 'Remote novel series',
      nameCn: '',
      platform: '书籍',
      episodeCount: 0,
      volumeCount: 3,
    );
    api.collection = const BangumiUserCollection(
      type: 3,
      episodeProgress: 0,
      volumeProgress: 2,
    );

    await service.syncNow();

    expect(api.patches.single, <String, dynamic>{'vol_status': 3, 'type': 2});
  });

  test(
    'sync restores a legacy novel reading position after outbox was cleared',
    () async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'legacy-novel',
          title: 'Legacy novel',
          epubPath: '/tmp/legacy.epub',
          extractDir: rootRegistry.toStored('/tmp/legacy'),
          chapterCount: 8,
          chaptersJson: '[]',
          importedAt: 1,
        ),
      );
      await db.upsertReaderPosition(
        ReaderPositionsCompanion.insert(
          bookUid: (await db.resolveEpubBookUid('legacy-novel'))!,
          sectionIndex: 2,
          normCharOffset: 5000,
          updatedAt: 4000,
        ),
      );
      await repository.saveMapping(
        mediaType: TrackingMediaType.book,
        mediaKey: 'legacy-novel',
        mediaTitle: 'Legacy novel',
        kind: TrackingKind.novel,
        subjectId: 88,
        subjectName: 'Remote novel',
        progressMode: TrackingProgressMode.chapter,
        progressOffset: 0,
      );
      api.collection = const BangumiUserCollection(
        type: 1,
        episodeProgress: 0,
        volumeProgress: 0,
      );
      expect(await repository.pendingCount(), 0);

      await service.syncNow();

      expect(api.patches.single, <String, dynamic>{'ep_status': 2, 'type': 3});
      expect(await repository.pendingCount(), 0);
      expect(
        preferences.getPref(
          kBookTrackingReconcileWatermarkPref,
          defaultValue: 0,
        ),
        isNonZero,
      );
    },
  );

  test('network failure keeps the update in the durable queue', () async {
    await repository.saveMapping(
      mediaType: TrackingMediaType.book,
      mediaKey: 'book',
      mediaTitle: 'Book',
      kind: TrackingKind.manga,
      subjectId: 7,
      subjectName: 'Remote book',
      progressMode: TrackingProgressMode.volume,
      progressOffset: 2,
    );
    await repository.enqueueProgress(
      mediaType: TrackingMediaType.book,
      mediaKey: 'book',
      localProgress: 0,
      completed: true,
    );
    api.error = const BangumiApiException(
      statusCode: 503,
      message: 'temporarily unavailable',
    );

    final MediaTrackingSyncResult result = await service.syncNow();

    expect(result.failed, 1);
    expect(await repository.pendingCount(), 1);
  });

  group('退避到期自动重试（BUG-1647）', () {
    late List<_FakeRetryTimer> scheduled;
    late MediaTrackingService retryService;

    setUp(() {
      scheduled = <_FakeRetryTimer>[];
      retryService = MediaTrackingService(
        repository: repository,
        preferences: preferences,
        userAgent: 'test-agent',
        apiFactory: (_) => api,
        retryTimerFactory: (Duration delay, void Function() callback) {
          final _FakeRetryTimer timer = _FakeRetryTimer(delay, callback);
          scheduled.add(timer);
          return timer;
        },
      );
    });

    tearDown(() {
      retryService.dispose();
    });

    Future<void> enqueueOneBookUpdate() async {
      await repository.saveMapping(
        mediaType: TrackingMediaType.book,
        mediaKey: 'book',
        mediaTitle: 'Book',
        kind: TrackingKind.manga,
        subjectId: 7,
        subjectName: 'Remote book',
        progressMode: TrackingProgressMode.volume,
        progressOffset: 0,
      );
      await repository.enqueueProgress(
        mediaType: TrackingMediaType.book,
        mediaKey: 'book',
        localProgress: 1,
        completed: false,
      );
    }

    test('发送失败后按退避安排自动重试，到期触发即重发成功', () async {
      await enqueueOneBookUpdate();
      api.error = const BangumiApiException(
        statusCode: 503,
        message: 'temporarily unavailable',
      );

      final MediaTrackingSyncResult failedRound = await retryService.syncNow();

      expect(failedRound.failed, 1);
      expect(scheduled, hasLength(1), reason: '失败后必须安排退避重试，否则只能手动同步');
      final _FakeRetryTimer timer = scheduled.single;
      // 首次失败退避 30s：安排的延迟应逼近它（调度与落库间的耗时只会更短）。
      expect(timer.delay.inMilliseconds, lessThanOrEqualTo(30000));
      expect(timer.delay.inMilliseconds, greaterThan(20000));

      // 模拟退避窗口走完：把行重置为到期，再触发定时器回调。
      api.error = null;
      await repository.retryAllNow();
      timer.callback();
      // 回调里的 syncNow 已在飞行中，这里拿到同一个 future 等它收尾。
      await retryService.syncNow();

      expect(await repository.pendingCount(), 0, reason: '到期重试应把失败行真正发出去');
      expect(api.creates, isNotEmpty);
    });

    test('长期失败的行退避钳在 6 小时，不因指数溢出变成每 5 秒重发（BUG-5453）', () async {
      await enqueueOneBookUpdate();
      // 真库里令牌过期的那行已失败上万次：2^(n-1) 在 n≈60 后溢出，退避曾归零 / 变负。
      for (final int attempts in <int>[58, 59, 63, 64, 11308]) {
        await db
            .update(db.mediaTrackingOutbox)
            .write(
              MediaTrackingOutboxCompanion(
                attemptCount: Value<int>(attempts),
                nextAttemptAt: const Value<int>(0),
              ),
            );
        final MediaTrackingOutboxRow row = await db
            .select(db.mediaTrackingOutbox)
            .getSingle();
        await repository.markFailed(row, 'boom', nowMs: 1000);
        final MediaTrackingOutboxRow failed = await db
            .select(db.mediaTrackingOutbox)
            .getSingle();
        expect(
          failed.nextAttemptAt,
          1000 + 6 * 60 * 60 * 1000,
          reason: '第 ${attempts + 1} 次失败也必须退避满 6 小时',
        );
      }

      // 服务侧：被拒的令牌让这行失败后，重试定时器挂在 6 小时后而不是 5 秒后。
      await db
          .update(db.mediaTrackingOutbox)
          .write(
            const MediaTrackingOutboxCompanion(
              attemptCount: Value<int>(11308),
              nextAttemptAt: Value<int>(0),
            ),
          );
      api.error = const BangumiApiException(statusCode: 401, message: 'nope');
      await retryService.syncNow();
      expect(scheduled, hasLength(1));
      expect(
        scheduled.single.delay,
        greaterThan(const Duration(hours: 5)),
        reason: '退避归零会让同步每 5 秒空转一轮',
      );
    });

    test('下一轮同步开始时取消旧定时器，零待办不再安排新的', () async {
      await enqueueOneBookUpdate();
      api.error = const BangumiApiException(statusCode: 500, message: 'boom');
      await retryService.syncNow();
      expect(scheduled, hasLength(1));

      api.error = null;
      await retryService.syncNow(force: true);

      expect(scheduled.single.cancelled, isTrue, reason: '重新同步后旧定时器必须作废');
      expect(scheduled, hasLength(1), reason: 'outbox 清空后不该再挂新定时器');
      expect(await repository.pendingCount(), 0);
    });

    test('未配置令牌时不安排重试定时器', () async {
      await preferences.setPref(kBangumiAccessTokenPref, '');
      await enqueueOneBookUpdate();

      await retryService.syncNow();

      expect(scheduled, isEmpty);
    });
  });

  test(
    'video completion reuses scraped Bangumi subject and creates mapping',
    () async {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video-1',
          title: '葬送的芙莉莲 01',
          videoPath: rootRegistry.toStored(r'C:\Anime\Frieren\01.mkv'),
        ),
      );
      await db.upsertVideoScrapeMeta(
        VideoScrapeMetaCompanion.insert(
          bookUid: 'video-1',
          source: 'bangumi',
          subjectId: '400602',
          title: '葬送的芙莉莲',
          scrapedAt: DateTime.now(),
        ),
      );

      await service.recordVideoCompleted(bookUid: 'video-1', episodeIndex: 0);
      await service.syncNow();

      final MediaTrackingMappingRow? mapping = await repository.findMapping(
        mediaType: TrackingMediaType.video,
        mediaKey: 'video-1',
      );
      expect(mapping, isNotNull);
      expect(mapping!.subjectId, 400602);
      expect(mapping.subjectName, '葬送的芙莉莲');
      expect(mapping.progressMode, TrackingProgressMode.episode.value);
      expect(api.searches, isEmpty, reason: '已刮出的 Bangumi id 不应重复搜索');
    },
  );

  test('novel progress creates a unique exact-title chapter mapping', () async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'novel-key',
        title: '药屋少女的呢喃',
        epubPath: '/tmp/novel.epub',
        extractDir: rootRegistry.toStored('/tmp/novel'),
        chapterCount: 12,
        chaptersJson: '[]',
        importedAt: 1,
      ),
    );
    api.searchResults = const <BangumiSubject>[
      BangumiSubject(
        id: 225878,
        type: 1,
        name: '薬屋のひとりごと',
        nameCn: '药屋少女的呢喃',
        platform: '书籍',
        episodeCount: 12,
        volumeCount: 1,
      ),
    ];

    await service.recordBookProgress(
      bookKey: 'novel-key',
      completedChapterCount: 3,
      completed: false,
    );
    await service.syncNow();

    final MediaTrackingMappingRow? mapping = await repository.findMapping(
      mediaType: TrackingMediaType.book,
      mediaKey: 'novel-key',
    );
    expect(mapping, isNotNull);
    expect(mapping!.kind, TrackingKind.novel.value);
    expect(mapping.progressMode, TrackingProgressMode.chapter.value);
    expect(mapping.progressOffset, 0);
    expect(api.searches.single, (keyword: '药屋少女的呢喃', subjectType: 1));
  });

  test(
    'novel series selects novel over same-title manga and syncs chapter',
    () async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'series-volume-1',
          title: '同名系列 01 (MFブックス)',
          epubPath: '/tmp/series-1.epub',
          extractDir: rootRegistry.toStored('/tmp/series-1'),
          chapterCount: 4,
          chaptersJson: '''
[
  {"href":"text/nav.xhtml"},
  {"href":"text/chapter-1.xhtml"},
  {"href":"text/illustration.xhtml"},
  {"href":"text/chapter-2.xhtml"}
]
''',
          tocJson: const Value<String>('''
[
  {"title":"目次","href":"text/nav.xhtml"},
  {"title":"第一話","href":"text/chapter-1.xhtml"},
  {"title":"第二話","href":"text/chapter-2.xhtml"}
]
'''),
          importedAt: 1,
        ),
      );
      await db.upsertReaderPosition(
        ReaderPositionsCompanion.insert(
          bookUid: (await db.resolveEpubBookUid('series-volume-1'))!,
          sectionIndex: 2,
          normCharOffset: 0,
          updatedAt: 2,
        ),
      );
      api.searchResults = const <BangumiSubject>[
        BangumiSubject(
          id: 10,
          type: 1,
          name: '同名系列',
          nameCn: '',
          platform: '漫画',
          episodeCount: 120,
          volumeCount: 12,
        ),
        BangumiSubject(
          id: 20,
          type: 1,
          name: '同名系列',
          nameCn: '',
          platform: '小说',
          episodeCount: 262,
          volumeCount: 26,
        ),
      ];
      api.subject = const BangumiSubject(
        id: 20,
        type: 1,
        name: '同名系列',
        nameCn: '',
        platform: '小说',
        episodeCount: 262,
        volumeCount: 26,
      );
      api.collection = const BangumiUserCollection(
        type: 1,
        episodeProgress: 0,
        volumeProgress: 0,
      );

      await service.recordBookProgress(
        bookKey: 'series-volume-1',
        completedChapterCount: 17,
        completed: false,
      );
      await service.syncNow();
      while (await repository.pendingCount() > 0) {
        await service.syncNow();
      }

      final MediaTrackingMappingRow? volumeMapping = await repository
          .findMapping(
            mediaType: TrackingMediaType.book,
            mediaKey: 'series-volume-1',
          );
      final MediaTrackingMappingRow? chapterMapping = await repository
          .findMapping(
            mediaType: TrackingMediaType.bookChapter,
            mediaKey: 'series-volume-1',
          );
      expect(volumeMapping, isNotNull);
      expect(volumeMapping!.subjectId, 20);
      expect(volumeMapping.progressMode, TrackingProgressMode.volume.value);
      expect(volumeMapping.progressOffset, 1);
      expect(chapterMapping, isNotNull);
      expect(chapterMapping!.subjectId, 20);
      expect(chapterMapping.progressOffset, 0);
      expect(api.searches.single, (keyword: '同名系列', subjectType: 1));
      expect(
        api.patches,
        anyElement(equals(<String, dynamic>{'ep_status': 1})),
        reason: '章节进度必须按 TOC 逻辑章节上报，不能使用 17 个 spine 文件',
      );
      expect(api.patches, anyElement(equals(<String, dynamic>{'type': 3})));

      await db.upsertReaderPosition(
        ReaderPositionsCompanion.insert(
          bookUid: (await db.resolveEpubBookUid('series-volume-1'))!,
          sectionIndex: 3,
          normCharOffset: 10000,
          updatedAt: 3,
        ),
      );
      await db.markEpubBookCompletedIfUnset(
        'series-volume-1',
        DateTime.fromMillisecondsSinceEpoch(3),
      );
      await service.recordBookProgress(
        bookKey: 'series-volume-1',
        completedChapterCount: 99,
        completed: true,
      );
      await service.syncNow();
      while (await repository.pendingCount() > 0) {
        await service.syncNow();
      }

      expect(
        api.patches,
        anyElement(equals(<String, dynamic>{'vol_status': 1, 'type': 3})),
        reason: '读完第 1/26 卷只增加卷数，收藏仍须保持在读',
      );
      expect(
        api.patches,
        anyElement(equals(<String, dynamic>{'ep_status': 2})),
      );
    },
  );

  test('私密书无映射时 recordBookProgress 不向 Bangumi 搜索；公开书会搜（对照）', () async {
    Future<void> seed(String key) => db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: key,
        title: 'Title $key',
        epubPath: '/tmp/$key.epub',
        extractDir: rootRegistry.toStored('/tmp/$key'),
        chapterCount: 10,
        chaptersJson: '[]',
        importedAt: 1,
      ),
    );
    await seed('secret');
    await seed('open');
    await db.setMediaPrivate(TagHostKind.epub, 'secret', true);

    await service.recordBookProgress(
      bookKey: 'secret',
      completedChapterCount: 3,
      completed: false,
    );
    await service.syncNow();
    expect(api.searches, isEmpty, reason: '私密作品的标题不得发往 Bangumi');
    expect(
      await repository.findMapping(
        mediaType: TrackingMediaType.book,
        mediaKey: 'secret',
      ),
      isNull,
    );
    expect(await repository.pendingCount(), 0);

    await service.recordBookProgress(
      bookKey: 'open',
      completedChapterCount: 3,
      completed: false,
    );
    expect(api.searches, isNotEmpty, reason: '对照：公开书照常自动映射搜索');
  });

  group('recordBookProgress 的返回值 = 这份进度是否落定（BUG-4807）', () {
    Future<void> seedNovel() => db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'novel-key',
        title: '药屋少女的呢喃',
        epubPath: '/tmp/novel.epub',
        extractDir: rootRegistry.toStored('/tmp/novel'),
        chapterCount: 12,
        chaptersJson: '[]',
        importedAt: 1,
      ),
    );
    Future<bool> record({int chapters = 3}) => service.recordBookProgress(
      bookKey: 'novel-key',
      completedChapterCount: chapters,
      completed: false,
    );

    test('站点搜索失败：正常返回但没落定；映射建好后同一份进度才落定', () async {
      await seedNovel();
      // 阅读器的去重只认这个返回值：搜索的网络错误被服务吞成正常返回，若把
      // 「没抛错」当成已报，这本书要到完成章数变了才会再报。
      api.error = Exception('offline');
      expect(await record(), isFalse);
      expect(api.searches, hasLength(1));
      expect(await repository.pendingCount(), 0);

      // 未命中窗内再来：不再搜索，仍然没落定。
      expect(await record(), isFalse);
      expect(api.searches, hasLength(1));

      // 网络恢复，用户手动关联（或窗过后搜索命中）——同一份进度这次入队。
      api.error = null;
      await repository.saveMapping(
        mediaType: TrackingMediaType.book,
        mediaKey: 'novel-key',
        mediaTitle: '药屋少女的呢喃',
        kind: TrackingKind.novel,
        subjectId: 225878,
        subjectName: '薬屋のひとりごと',
        progressMode: TrackingProgressMode.chapter,
        progressOffset: 0,
      );
      expect(await record(), isTrue);
      expect(await repository.pendingCount(), 1);

      // 已在队列里的进度再报一次：没有新东西入队，仍算落定。
      expect(await record(), isTrue);
      // 入队会起一轮后台同步：等它跑完再让 tearDown 关库。
      await service.syncNow();
    });

    test('搜索没有唯一高置信结果：没落定', () async {
      await seedNovel();
      api.searchResults = const <BangumiSubject>[];
      expect(await record(), isFalse);
      expect(api.searches, hasLength(1));
    });

    test('搜索命中并入队：第一次调用就落定', () async {
      await seedNovel();
      api.searchResults = const <BangumiSubject>[
        BangumiSubject(
          id: 225878,
          type: 1,
          name: '薬屋のひとりごと',
          nameCn: '药屋少女的呢喃',
          platform: '书籍',
          episodeCount: 12,
          volumeCount: 1,
        ),
      ];
      expect(await record(), isTrue);
      expect(await repository.pendingCount(), 1);
      await service.syncNow();
    });

    test('追踪关着：不算落定', () async {
      await seedNovel();
      await repository.saveMapping(
        mediaType: TrackingMediaType.book,
        mediaKey: 'novel-key',
        mediaTitle: '药屋少女的呢喃',
        kind: TrackingKind.novel,
        subjectId: 225878,
        subjectName: '薬屋のひとりごと',
        progressMode: TrackingProgressMode.chapter,
        progressOffset: 0,
      );
      final MediaTrackingService off = MediaTrackingService(
        repository: repository,
        preferences: preferences,
        userAgent: 'test-agent',
        apiFactory: (_) => api,
        trackingOn: () => false,
      );
      addTearDown(off.dispose);
      expect(
        await off.recordBookProgress(
          bookKey: 'novel-key',
          completedChapterCount: 3,
          completed: false,
        ),
        isFalse,
      );
      expect(await repository.pendingCount(), 0);
    });
  });

  test(
    'PDF auto mapping reports one volume only after completion and is idempotent',
    () async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'pdf-key',
          title: '单册 PDF 第3卷',
          epubPath: '/tmp/single.pdf',
          extractDir: rootRegistry.toStored('/tmp/pdf'),
          chapterCount: 200,
          chaptersJson: '[]',
          importedAt: 1,
          format: const Value<String>('pdf'),
        ),
      );
      await db.upsertReaderPosition(
        ReaderPositionsCompanion.insert(
          bookUid: (await db.resolveEpubBookUid('pdf-key'))!,
          sectionIndex: 137,
          normCharOffset: 5000,
          updatedAt: 2,
        ),
      );
      api.searchResults = const <BangumiSubject>[
        BangumiSubject(
          id: 2289,
          type: 1,
          name: '单册 PDF',
          nameCn: '',
          platform: '小说',
          episodeCount: 12,
          volumeCount: 1,
        ),
      ];
      api.subject = api.searchResults.single;

      await service.recordBookProgress(
        bookKey: 'pdf-key',
        completedChapterCount: 137,
        completed: false,
      );
      await service.syncNow();

      final MediaTrackingMappingRow? mapping = await repository.findMapping(
        mediaType: TrackingMediaType.book,
        mediaKey: 'pdf-key',
      );
      expect(mapping, isNotNull);
      expect(mapping!.progressMode, TrackingProgressMode.volume.value);
      expect(
        mapping.progressOffset,
        1,
        reason: '一本 PDF 只算一卷，不能因标题带“第3卷”猜测此前两卷也已读',
      );
      expect(
        await repository.findMapping(
          mediaType: TrackingMediaType.bookChapter,
          mediaKey: 'pdf-key',
        ),
        isNull,
        reason: 'PDF 没有章节进度，不应创建章节伴随映射',
      );
      expect(api.createSubjectIds, <int>[2289]);
      expect(api.creates.single, <String, dynamic>{
        'type': 3,
      }, reason: '未完成 PDF 可以标记在读，但不能把第 137 页或本卷计入进度');

      api.collection = const BangumiUserCollection(
        type: 3,
        episodeProgress: 0,
        volumeProgress: 0,
      );
      await db.markEpubBookCompletedIfUnset(
        'pdf-key',
        DateTime.fromMillisecondsSinceEpoch(3),
      );
      await service.recordBookProgress(
        bookKey: 'pdf-key',
        completedChapterCount: 200,
        completed: true,
      );
      await service.syncNow();

      expect(api.patchSubjectIds, <int>[2289]);
      expect(api.patches.single, <String, dynamic>{
        'vol_status': 1,
        'type': 2,
      }, reason: '明确完成一本 PDF 后只上报 1 卷，并将单卷条目标为读过');

      await service.recordBookProgress(
        bookKey: 'pdf-key',
        completedChapterCount: 200,
        completed: true,
      );
      await service.syncNow();
      expect(api.patches, hasLength(1), reason: '重复完成回调必须幂等，不二次写 Bangumi');
    },
  );

  test(
    'manual PDF chapter mapping is preserved and never reports page progress',
    () async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'manual-pdf',
          title: '手动映射 PDF',
          epubPath: '/tmp/manual.pdf',
          extractDir: rootRegistry.toStored('/tmp/manual-pdf'),
          chapterCount: 88,
          chaptersJson: '[]',
          importedAt: 1,
          format: const Value<String>('pdf'),
        ),
      );
      await repository.saveMapping(
        mediaType: TrackingMediaType.book,
        mediaKey: 'manual-pdf',
        mediaTitle: '手动映射 PDF',
        kind: TrackingKind.novel,
        subjectId: 2290,
        subjectName: '用户选择的条目',
        progressMode: TrackingProgressMode.chapter,
        progressOffset: 7,
      );

      await service.recordBookProgress(
        bookKey: 'manual-pdf',
        completedChapterCount: 88,
        completed: true,
      );
      await service.syncNow();

      final MediaTrackingMappingRow mapping = (await repository.findMapping(
        mediaType: TrackingMediaType.book,
        mediaKey: 'manual-pdf',
      ))!;
      expect(mapping.subjectId, 2290);
      expect(mapping.progressMode, TrackingProgressMode.chapter.value);
      expect(mapping.progressOffset, 7);
      expect(api.searches, isEmpty);
      expect(api.creates, isEmpty);
      expect(api.patches, isEmpty);
      expect(await repository.pendingCount(), 0);
    },
  );

  test(
    'manga volume suffix reports previous volumes while current is reading',
    () async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'manga-key',
          title: '迷宫饭 第3卷',
          epubPath: '/tmp/manga/manga.json',
          extractDir: rootRegistry.toStored('/tmp/manga'),
          chapterCount: 200,
          chaptersJson: '[]',
          importedAt: 1,
          format: const Value<String>('manga'),
        ),
      );
      api.searchResults = const <BangumiSubject>[
        BangumiSubject(
          id: 110993,
          type: 1,
          name: 'ダンジョン飯',
          nameCn: '迷宫饭',
          platform: '漫画',
          episodeCount: 0,
          volumeCount: 14,
        ),
      ];

      await service.recordBookProgress(
        bookKey: 'manga-key',
        completedChapterCount: 80,
        completed: false,
      );

      final MediaTrackingMappingRow? mapping = await repository.findMapping(
        mediaType: TrackingMediaType.book,
        mediaKey: 'manga-key',
      );
      expect(mapping, isNotNull);
      expect(mapping!.kind, TrackingKind.manga.value);
      expect(mapping.progressMode, TrackingProgressMode.volume.value);
      expect(mapping.progressOffset, 3);
      expect(await repository.pendingCount(), 1);
      await service.syncNow();
      expect(
        await repository.pendingCount(),
        0,
        reason: '漫画页码不能误写成 Bangumi 章节进度',
      );
      expect(api.creates.single, <String, dynamic>{
        'vol_status': 2,
        'type': 3,
      }, reason: '开始第 3 卷只代表前 2 卷已读，当前收藏应为在读');

      api.error = const BangumiApiException(
        statusCode: 503,
        message: 'keep queued',
      );
      await service.recordBookProgress(
        bookKey: 'manga-key',
        completedChapterCount: 200,
        completed: true,
      );
      await service.syncNow();
      expect(await repository.pendingCount(), 1);
    },
  );

  test('ambiguous exact-title book results are not auto-mapped', () async {
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: 'ambiguous-key',
        title: '同名作品',
        epubPath: '/tmp/ambiguous.epub',
        extractDir: rootRegistry.toStored('/tmp/ambiguous'),
        chapterCount: 2,
        chaptersJson: '[]',
        importedAt: 1,
      ),
    );
    api.searchResults = const <BangumiSubject>[
      BangumiSubject(
        id: 1,
        type: 1,
        name: '同名作品',
        nameCn: '',
        platform: '书籍',
        episodeCount: 0,
        volumeCount: 0,
      ),
      BangumiSubject(
        id: 2,
        type: 1,
        name: '同名作品',
        nameCn: '',
        platform: '书籍',
        episodeCount: 0,
        volumeCount: 0,
      ),
    ];

    await service.recordBookProgress(
      bookKey: 'ambiguous-key',
      completedChapterCount: 1,
      completed: false,
    );

    expect(
      await repository.findMapping(
        mediaType: TrackingMediaType.book,
        mediaKey: 'ambiguous-key',
      ),
      isNull,
    );
  });

  group('游戏收藏状态同步', () {
    Future<void> insertGame(
      String id, {
      required String name,
      int playStatus = 0,
    }) => db.upsertGalgame(
      GalgamesCompanion.insert(
        id: id,
        name: name,
        exePath: rootRegistry.toStored('C:\\games\\$id.exe'),
        workdir: rootRegistry.toStored('C:\\games'),
        addedAt: 1000,
        playStatus: Value<int>(playStatus),
      ),
    );

    Future<void> scrapeBangumi(String gameId, String subjectId) =>
        db.upsertGalgameSource(
          GalgameSourcesCompanion.insert(
            gameId: gameId,
            source: 'bgm',
            externalId: Value<String?>(subjectId),
            dataJson: '{}',
            fetchedAt: 1000,
          ),
        );

    test('已刮削的游戏用 Bangumi 条目建映射并创建收藏', () async {
      await insertGame('g1', name: 'Sakura no Uta');
      await scrapeBangumi('g1', '4242');

      await service.recordGameStatus(gameId: 'g1', status: 3);
      // recordGameStatus 内部是 unawaited(syncNow())；syncNow 会返回同一个
      // in-flight future，await 它即可等到后台同步真正跑完。
      await service.syncNow();

      final MediaTrackingMappingRow? mapping = await repository.findMapping(
        mediaType: TrackingMediaType.game,
        mediaKey: 'g1',
      );
      expect(mapping, isNotNull);
      expect(mapping!.subjectId, 4242);
      expect(mapping.kind, TrackingKind.game.value);
      expect(mapping.progressMode, TrackingProgressMode.status.value);
      // offset 必须是 0，否则收藏 type 会被算成另一个状态。
      expect(mapping.progressOffset, 0);
      expect(api.creates, <Map<String, dynamic>>[
        <String, dynamic>{'type': 3},
      ]);
      // 游戏条目没有话数，绝不能去动 ep_status。
      expect(api.episodePatches, isEmpty);
    });

    test('状态回退如实同步：玩过 → 在玩', () async {
      await insertGame('g1', name: 'Sakura no Uta');
      await scrapeBangumi('g1', '4242');
      api.collection = const BangumiUserCollection(
        type: 2,
        episodeProgress: 0,
        volumeProgress: 0,
      );

      await service.recordGameStatus(gameId: 'g1', status: 3);
      await service.syncNow();

      expect(api.patches, <Map<String, dynamic>>[
        <String, dynamic>{'type': 3},
      ]);
    });

    test('远端状态已经一致时不发多余请求', () async {
      await insertGame('g1', name: 'Sakura no Uta');
      await scrapeBangumi('g1', '4242');
      api.collection = const BangumiUserCollection(
        type: 3,
        episodeProgress: 0,
        volumeProgress: 0,
      );

      await service.recordGameStatus(gameId: 'g1', status: 3);
      await service.syncNow();

      expect(api.patches, isEmpty);
      expect(api.creates, isEmpty);
    });

    test('未设置状态(0)不上报', () async {
      await insertGame('g1', name: 'Sakura no Uta', playStatus: 0);
      await scrapeBangumi('g1', '4242');

      await service.recordGameStatus(gameId: 'g1', status: 0);

      expect(
        await repository.findMapping(
          mediaType: TrackingMediaType.game,
          mediaKey: 'g1',
        ),
        isNull,
      );
      expect(api.creates, isEmpty);
      expect(api.patches, isEmpty);
    });

    test('未刮削时按名字搜游戏条目(type 4)，匹配不唯一就不建映射', () async {
      await insertGame('g1', name: 'Generic Title');
      api.searchResults = const <BangumiSubject>[
        BangumiSubject(
          id: 11,
          type: 4,
          name: 'Generic Title',
          nameCn: '',
          platform: '游戏',
          episodeCount: 0,
          volumeCount: 0,
        ),
        BangumiSubject(
          id: 12,
          type: 4,
          name: 'Generic Title',
          nameCn: '',
          platform: '游戏',
          episodeCount: 0,
          volumeCount: 0,
        ),
      ];

      await service.recordGameStatus(gameId: 'g1', status: 3);

      expect(api.searches.single.subjectType, 4);
      expect(
        await repository.findMapping(
          mediaType: TrackingMediaType.game,
          mediaKey: 'g1',
        ),
        isNull,
      );
      expect(api.creates, isEmpty);
    });

    test('连上账号后对账补发此前已设置的状态', () async {
      await insertGame('g1', name: 'Sakura no Uta', playStatus: 4);
      await scrapeBangumi('g1', '4242');

      // 换账号会把水位归零，强制从本地事实重建一次。
      await service.setAccessToken('token');
      await service.syncNow(force: true);

      expect(api.creates, <Map<String, dynamic>>[
        <String, dynamic>{'type': 4},
      ]);
    });
  });

  test('Bangumi 条目类型按 kind 映射', () {
    expect(bangumiSubjectTypeOf(TrackingKind.anime), 2);
    expect(bangumiSubjectTypeOf(TrackingKind.game), 4);
    expect(bangumiSubjectTypeOf(TrackingKind.novel), 1);
    expect(bangumiSubjectTypeOf(TrackingKind.manga), 1);
  });

  // BUG-1220：整条追踪链路原本零可观测——成功即删 outbox 行、失败只进错误日志并
  // 退避最长 6 小时、没建映射就静默返回。用户「看完了没反应」时无从判断断在哪一段。
  group('可见状态快照（BUG-1220）', () {
    Future<void> saveAnimeMapping() => repository.saveMapping(
      mediaType: TrackingMediaType.videoCollection,
      mediaKey: '8',
      mediaTitle: 'Anime',
      kind: TrackingKind.anime,
      subjectId: 88,
      subjectName: 'Remote anime',
      progressMode: TrackingProgressMode.episode,
      progressOffset: 1,
    );

    test('从未同步过与同步过零待办可区分', () async {
      final MediaTrackingStatus before = await service.loadStatus();
      expect(before.hasNeverSynced, isTrue);
      expect(before.configured, isTrue);

      // 队列本来就空：这一轮什么都没发出去，但确实跑过一次同步。成功即删行的
      // 设计下，若不落「上次同步」，这个状态与「从没跑过」在 UI 上完全同形。
      await service.syncNow(force: true);

      final MediaTrackingStatus after = await service.loadStatus();
      expect(after.hasNeverSynced, isFalse);
      expect(after.lastSyncAt, greaterThan(0));
      expect(after.pending, 0);
    });

    test('未配置令牌时同步不谎报「已同步过」', () async {
      await preferences.setPref(kBangumiAccessTokenPref, '');

      await service.syncNow(force: true);

      final MediaTrackingStatus status = await service.loadStatus();
      expect(status.configured, isFalse);
      expect(status.hasNeverSynced, isTrue, reason: '没有令牌那一轮一条都发不出去，不能记成同步过');
    });

    test('失败待办在退避窗口内仍带原因外显', () async {
      await saveAnimeMapping();
      await repository.enqueueProgress(
        mediaType: TrackingMediaType.videoCollection,
        mediaKey: '8',
        localProgress: 1,
        completed: false,
      );
      api.error = const BangumiApiException(statusCode: 500, message: 'boom');

      final MediaTrackingSyncResult result = await service.syncNow(force: true);
      expect(result.failed, 1);

      // markFailed 把 nextAttemptAt 推到 30 秒后：发送侧（dueUpdates）此刻应看不到
      // 这一行，展示侧（loadStatus）必须照样能说出失败原因，否则退避窗口就是一个
      // 「零待办、零错误」的假象。
      expect(await repository.dueUpdates(), isEmpty);
      final MediaTrackingStatus status = await service.loadStatus();
      expect(status.pending, 1);
      expect(status.failures, hasLength(1));
      expect(status.failures.single.mediaTitle, 'Anime');
      expect(status.failures.single.error, contains('500'));
      expect(status.hasProblem, isTrue);
    });

    test('令牌被拒记成 unauthorized 状态', () async {
      await saveAnimeMapping();
      await repository.enqueueProgress(
        mediaType: TrackingMediaType.videoCollection,
        mediaKey: '8',
        localProgress: 1,
        completed: false,
      );
      api.error = const BangumiApiException(statusCode: 401, message: 'nope');

      await service.syncNow(force: true);

      final MediaTrackingStatus status = await service.loadStatus();
      expect(status.unauthorized, isTrue);
      expect(status.hasProblem, isTrue);
    });

    test('connect 记住账号名，换令牌清掉旧账号', () async {
      final BangumiUser user = await service.connect('fresh-token');

      expect(user.nickname, 'Alice');
      expect(service.accountName, 'Alice');
      expect(service.accessToken, 'fresh-token');
      expect((await service.loadStatus()).accountName, 'Alice');

      await service.setAccessToken('another-token');
      expect(
        service.accountName,
        isEmpty,
        reason: '账号名属于旧令牌，换令牌后必须失效，不能挂着上一个账号',
      );
    });

    test('待发送计数走 COUNT(*)，不被展示上限截断', () async {
      // allPending 带展示上限（默认 50 行），计数若跟着它走，待办多于上限时就会
      // 把「待发送 N 项」少报成上限值。
      for (int i = 0; i < 55; i++) {
        await repository.saveMapping(
          mediaType: TrackingMediaType.video,
          mediaKey: 'v$i',
          mediaTitle: 'Video $i',
          kind: TrackingKind.anime,
          subjectId: 1000 + i,
          subjectName: 'Remote $i',
          progressMode: TrackingProgressMode.episode,
          progressOffset: 1,
        );
        await repository.enqueueProgress(
          mediaType: TrackingMediaType.video,
          mediaKey: 'v$i',
          localProgress: 1,
          completed: false,
        );
      }

      final MediaTrackingStatus status = await service.loadStatus();

      expect(status.pending, 55);
    });

    test('伴随的 bookChapter 映射不作为独立条目外显', () async {
      await repository.saveMapping(
        mediaType: TrackingMediaType.book,
        mediaKey: 'book-1',
        mediaTitle: 'Novel',
        kind: TrackingKind.novel,
        subjectId: 77,
        subjectName: 'Remote novel',
        progressMode: TrackingProgressMode.volume,
        progressOffset: 2,
      );
      await repository.saveMapping(
        mediaType: TrackingMediaType.bookChapter,
        mediaKey: 'book-1',
        mediaTitle: 'Novel',
        kind: TrackingKind.novel,
        subjectId: 77,
        subjectName: 'Remote novel',
        progressMode: TrackingProgressMode.chapter,
        progressOffset: 12,
      );

      final MediaTrackingStatus status = await service.loadStatus();

      expect(status.mappings, hasLength(1));
      expect(status.mappings.single.mediaType, TrackingMediaType.book.value);
    });

    test('同步结束自增 statusRevision 供 UI 刷新', () async {
      final int before = service.statusRevision.value;

      await service.syncNow(force: true);

      expect(service.statusRevision.value, greaterThan(before));
    });

    test('自动匹配重试绕过十分钟 miss 退避并立即重新关联', () async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'retry-book',
          title: 'Retry Book',
          epubPath: '/tmp/retry.epub',
          extractDir: rootRegistry.toStored('/tmp/retry'),
          chapterCount: 4,
          chaptersJson: '[]',
          importedAt: 1,
        ),
      );
      await db.upsertReaderPosition(
        ReaderPositionsCompanion.insert(
          bookUid: (await db.resolveEpubBookUid('retry-book'))!,
          sectionIndex: 2,
          normCharOffset: 0,
          updatedAt: 2,
        ),
      );

      await service.recordBookProgress(
        bookKey: 'retry-book',
        completedChapterCount: 2,
        completed: false,
      );
      expect(api.searches, hasLength(1));
      expect((await service.loadStatus()).automaticMappingMissCount, 1);

      // 普通事件仍被十分钟退避挡住；显式重试必须绕过它。
      await service.recordBookProgress(
        bookKey: 'retry-book',
        completedChapterCount: 2,
        completed: false,
      );
      expect(api.searches, hasLength(1));

      api.searchResults = const <BangumiSubject>[
        BangumiSubject(
          id: 99,
          type: 1,
          name: 'Retry Book',
          nameCn: '',
          platform: '小说',
          episodeCount: 4,
          volumeCount: 1,
        ),
      ];
      final MediaTrackingMappingRetryResult result = await service
          .retryAutomaticMappings();

      expect(result.attempted, 1);
      expect(result.matched, 1);
      expect(api.searches, hasLength(2), reason: '重试必须真的再次请求匹配');
      expect((await service.loadStatus()).automaticMappingMissCount, 0);
      expect(
        await repository.findMapping(
          mediaType: TrackingMediaType.book,
          mediaKey: 'retry-book',
        ),
        isNotNull,
      );
      expect(api.creates, <Map<String, dynamic>>[
        <String, dynamic>{'ep_status': 2, 'type': 3},
      ]);
    });

    test('手动关联后当前权威进度补发一次且后续同步幂等', () async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'manual-book',
          title: 'Manual Book',
          epubPath: '/tmp/manual.epub',
          extractDir: rootRegistry.toStored('/tmp/manual'),
          chapterCount: 4,
          chaptersJson: '[]',
          importedAt: 1,
        ),
      );
      await db.upsertReaderPosition(
        ReaderPositionsCompanion.insert(
          bookUid: (await db.resolveEpubBookUid('manual-book'))!,
          sectionIndex: 2,
          normCharOffset: 0,
          updatedAt: 2,
        ),
      );

      final MediaTrackingSyncResult result = await service
          .saveManualMappingAndSync(
            mediaType: TrackingMediaType.book,
            mediaKey: 'manual-book',
            mediaTitle: 'Manual Book',
            kind: TrackingKind.novel,
            subjectId: 77,
            subjectName: 'Remote manual book',
            progressMode: TrackingProgressMode.chapter,
            progressOffset: 0,
          );

      expect(result.succeeded, 1);
      expect(api.creates, <Map<String, dynamic>>[
        <String, dynamic>{'ep_status': 2, 'type': 3},
      ]);
      expect(await repository.pendingCount(), 0);

      await service.syncNow(force: true);
      expect(
        api.creates,
        hasLength(1),
        reason: '同一 mapping 水位后的重复同步不得再次补发当前进度',
      );
    });

    test('自动匹配网络失败保留可诊断 miss 状态', () async {
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'offline-book',
          title: 'Offline Book',
          epubPath: '/tmp/offline.epub',
          extractDir: rootRegistry.toStored('/tmp/offline'),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: 1,
        ),
      );
      api.error = const BangumiApiException(
        statusCode: 503,
        message: 'offline',
      );

      await service.recordBookProgress(
        bookKey: 'offline-book',
        completedChapterCount: 1,
        completed: false,
      );

      final MediaTrackingStatus status = await service.loadStatus();
      expect(status.automaticMappingMissCount, 1);
      expect(status.automaticMappingErrors, hasLength(1));
      expect(status.automaticMappingErrors.single, contains('503'));
      expect(status.hasProblem, isTrue);
    });
  });

  group('v64 多季分组合集：绕开结构性失真的合集级映射', () {
    /// S01×2 + S02×1 的多季 playlist（分组由 videoPath 文件名派生），返回
    /// collectionId。
    Future<int> seedMultiSeason() async {
      for (final (String uid, String title) in <(String, String)>[
        ('s1e1', 'Adachi to Shimamura S01E01'),
        ('s1e2', 'Adachi to Shimamura S01E02'),
        ('s2e1', 'Adachi to Shimamura S02E01'),
      ]) {
        await db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: uid,
            title: title,
            videoPath: rootRegistry.toStored('C:/anime/$title.mkv'),
          ),
        );
      }
      final int cid = await db.createMediaCollection(
        'Adachi to Shimamura',
        collectionType: 'playlist',
      );
      await db.addToCollection(cid, MediaKind.video, 's1e1');
      await db.addToCollection(cid, MediaKind.video, 's1e2');
      await db.addToCollection(cid, MediaKind.video, 's2e1');
      return cid;
    }

    /// 旧的「整合集 → 第一季 subject」映射（用户显式配置或旧版自动建）。
    Future<void> seedCollectionMapping(int cid) => repository.saveMapping(
      mediaType: TrackingMediaType.videoCollection,
      mediaKey: '$cid',
      mediaTitle: 'Adachi to Shimamura',
      kind: TrackingKind.anime,
      subjectId: 100,
      subjectName: '安達與島村',
      progressMode: TrackingProgressMode.episode,
      progressOffset: 1,
    );

    test('看完 S02E01：改走按集通道（第二季 subject + 季内集号），不再用合集下标', () async {
      final int cid = await seedMultiSeason();
      await seedCollectionMapping(cid);
      // 季度感知刮削结果：S02E01 已确认属于第二季 subject 200。
      await db.upsertVideoScrapeMeta(
        VideoScrapeMetaCompanion.insert(
          bookUid: 's2e1',
          source: 'bangumi',
          subjectId: '200',
          title: '安達與島村 2',
          scrapedAt: DateTime.now(),
        ),
      );

      api.episodes = const <BangumiEpisode>[
        BangumiEpisode(id: 11, type: 0, sort: 1),
        BangumiEpisode(id: 12, type: 0, sort: 2),
      ];

      // 修复前：branch ① 直接给合集映射入队 localProgress=episodeIndex=2 →
      // ep_status = 2 + offset(1) = 3 报给第一季 subject 100（12 集第一季时
      // 即「S02E01 被报成 E13」的同型错位），且**不会**建按集映射。
      await service.recordVideoCompleted(
        bookUid: 's2e1',
        collectionId: cid,
        episodeIndex: 2,
      );

      final MediaTrackingMappingRow? itemMapping = await repository.findMapping(
        mediaType: TrackingMediaType.video,
        mediaKey: 's2e1',
      );
      expect(
        itemMapping,
        isNotNull,
        reason: '多季合集必须落到按集映射（修复前在合集映射分支就 return 了）',
      );
      expect(itemMapping!.subjectId, 200, reason: '报到第二季条目，不是第一季');
      expect(itemMapping.progressOffset, 1, reason: '季内集号（S02E01 → 第 1 集）');
      // 合集级映射保留（绝不改写），但本次没有以它入队。
      expect(
        await repository.findMapping(
          mediaType: TrackingMediaType.videoCollection,
          mediaKey: '$cid',
        ),
        isNotNull,
      );
      // 收口 _enqueueAndSync 的后台 unawaited(syncNow())，防止其越过 tearDown
      // 撞已关闭的 db。
      await service.syncNow();
      expect(await repository.pendingCount(), 0);
    });

    test('单季合集（全员同组）：合集级映射行为不变（零破坏）', () async {
      for (final (String uid, String title) in <(String, String)>[
        ('e1', 'Solo Show 01'),
        ('e2', 'Solo Show 02'),
      ]) {
        await db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: uid,
            title: title,
            videoPath: rootRegistry.toStored('C:/anime/$title.mkv'),
          ),
        );
      }
      final int cid = await db.createMediaCollection(
        'Solo Show',
        collectionType: 'playlist',
      );
      await db.addToCollection(cid, MediaKind.video, 'e1');
      await db.addToCollection(cid, MediaKind.video, 'e2');
      await seedCollectionMapping(cid);
      api.episodes = const <BangumiEpisode>[
        BangumiEpisode(id: 11, type: 0, sort: 1),
        BangumiEpisode(id: 12, type: 0, sort: 2),
      ];

      await service.recordVideoCompleted(
        bookUid: 'e2',
        collectionId: cid,
        episodeIndex: 1,
      );

      expect(
        await repository.findMapping(
          mediaType: TrackingMediaType.video,
          mediaKey: 'e2',
        ),
        isNull,
        reason: '单季合集仍走合集映射，不建按集映射',
      );
      // 收口后台 sync（见上一测试注释）。
      await service.syncNow();
      expect(await repository.pendingCount(), 0);
    });

    test('多季合集里的 PV/特典（解析不出集号）：不上报也不建映射', () async {
      final int cid = await seedMultiSeason();
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'pv',
          title: 'Adachi to Shimamura Fan Disc',
          videoPath: rootRegistry.toStored(
            'C:/anime/Adachi to Shimamura Fan Disc.mkv',
          ),
        ),
      );
      await db.addToCollection(cid, MediaKind.video, 'pv');

      await service.recordVideoCompleted(
        bookUid: 'pv',
        collectionId: cid,
        episodeIndex: 3,
      );

      expect(
        await repository.findMapping(
          mediaType: TrackingMediaType.video,
          mediaKey: 'pv',
        ),
        isNull,
      );
      // 收口后台 sync（见上；本用例应零入队，drain 只是防御）。
      await service.syncNow();
      expect(await repository.pendingCount(), 0);
    });

    test('补发（loadCompletedVideoTrackingProgress）跳过多季合集的合集级映射', () async {
      final int cid = await seedMultiSeason();
      await seedCollectionMapping(cid);
      // 三集全部标完成：修复前会以 highestCompletedIndex=2 →「整部完结」补发给
      // 第一季 subject。
      for (final String uid in <String>['s1e1', 's1e2', 's2e1']) {
        await VideoProgressStore.of(
          db,
        ).markCompleted(uid, at: (DateTime.now()).millisecondsSinceEpoch);
      }

      final List<CompletedVideoTrackingProgress> progress = await repository
          .loadCompletedVideoTrackingProgress(afterMs: -1);
      expect(
        progress.where(
          (CompletedVideoTrackingProgress p) =>
              p.mediaType == TrackingMediaType.videoCollection,
        ),
        isEmpty,
        reason: '多季合集的整合集补发是结构性错位，必须跳过',
      );
    });
  });
}
