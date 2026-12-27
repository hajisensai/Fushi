// tests-for-changes: fushi/lib/**

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/library_finish_marks.dart';
import 'package:fushi/src/media/video/media_server/media_server_browser.dart';
import 'package:fushi/src/media/video/media_server/media_server_config.dart';
import 'package:fushi/src/media/video/media_server/media_server_library.dart';
import 'package:fushi/src/media/video/stream_video_launch.dart';
import 'package:fushi/src/media/video/video_watched_marks.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/sync/jellyfin_library_scope.dart';
import 'package:fushi/src/sync/remote_video_client.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/updates/video_library_update_probe.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/media_server_video_path.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/strm_file.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_playback_settings_store.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:fushi_engine/updates/update_feed_port.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../../helpers/source_corpus.dart';
import '../../../pages/media_server/fake_media_server_browser.dart';

/// 剧集带上剧名合集归属（与 Jellyfin / Plex 实现同口径），否则收养无从验证。
class _CollectionBrowser extends FakeMediaServerBrowser {
  _CollectionBrowser() : super(serverId: 'jellyfin:http://srv|u1');

  int coverFetchCalls = 0;

  @override
  String? coverUrl(
    MediaServerItem item, {
    int maxWidth = kMediaServerCoverMaxWidth,
    MediaServerImageKind kind = MediaServerImageKind.primary,
  }) => item.hasCover && kind == MediaServerImageKind.primary
      ? 'http://srv/Items/${item.id}/Images/Primary?maxWidth=$maxWidth&api_key=SECRET'
      : null;

  @override
  Future<Uint8List> fetchRemoteCover(String coverUrl) async {
    coverFetchCalls++;
    // 合法的最小 1x1 PNG（通过 writeCoverBytesAtomically 的可解码图片门禁）。
    return Uint8List.fromList(const <int>[
      0x89,
      0x50,
      0x4E,
      0x47,
      0x0D,
      0x0A,
      0x1A,
      0x0A,
      0x00,
      0x00,
      0x00,
      0x0D,
      0x49,
      0x48,
      0x44,
      0x52,
      0x00,
      0x00,
      0x00,
      0x01,
      0x00,
      0x00,
      0x00,
      0x01,
      0x08,
      0x06,
      0x00,
      0x00,
      0x00,
      0x1F,
      0x15,
      0xC4,
      0x89,
      0x00,
      0x00,
      0x00,
      0x0A,
      0x49,
      0x44,
      0x41,
      0x54,
      0x78,
      0x9C,
      0x63,
      0x00,
      0x01,
      0x00,
      0x00,
      0x05,
      0x00,
      0x01,
      0x0D,
      0x0A,
      0x2D,
      0xB4,
      0x00,
      0x00,
      0x00,
      0x00,
      0x49,
      0x45,
      0x4E,
      0x44,
      0xAE,
      0x42,
      0x60,
      0x82,
    ]);
  }

  @override
  RemoteVideoInfo toRemoteVideoInfo(MediaServerItem item) => RemoteVideoInfo(
    id: item.id,
    title: item.name,
    coverUrl: 'http://srv/Items/${item.id}/Images/Primary?api_key=SECRET',
    positionMs: 1234,
    collection: mediaServerCollectionOf(item),
  );
}

class _FakeConfig implements MediaServerConfig {
  _FakeConfig(this.browser);

  final MediaServerBrowser browser;

  @override
  MediaServerKind get kind => MediaServerKind.jellyfin;
  @override
  String get sourceId => browser.serverId;
  @override
  String get accountName => 'u1';
  @override
  List<String> get routeUrls => const <String>['http://srv'];
  @override
  String get effectiveServerUrl => 'http://srv';
  @override
  MediaServerConfig withActiveRoute(String url) => this;
  @override
  Map<String, Object?> toJson() => const <String, Object?>{};
  @override
  MediaServerBrowser buildBrowser({http.Client? httpClient}) => browser;
}

class _RecordingPublisher implements UpdateFeedPublisher {
  final List<UpdateFeedDraft> drafts = <UpdateFeedDraft>[];

  @override
  Future<void> publishBatch(
    UpdateFeedKind kind,
    List<UpdateFeedDraft> batch,
  ) async {
    drafts.addAll(batch);
  }
}

MediaServerItem _episode(String id, int season, int number) => MediaServerItem(
  id: id,
  name: 'Ep $number',
  type: MediaServerItemType.episode,
  seriesId: 'show',
  seriesName: 'The Show',
  seasonNumber: season,
  episodeNumber: number,
);

/// 服务器没给集号（Jellyfin `IndexNumber` / Plex `index` 为空）的集。
MediaServerItem _unnumbered(String id, int? season) => MediaServerItem(
  id: id,
  name: 'Special $id',
  type: MediaServerItemType.episode,
  seriesId: 'show',
  seriesName: 'The Show',
  seasonNumber: season,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VF5D4O_Tyx：缺号的集不占 0 号槽', () {
    test('缺集号排在本季有号的集之后、下一季之前；缺季号排在所有季之后', () {
      int slot(MediaServerItem item) =>
          mediaServerCollectionOf(item)!.sortIndex;
      final int s1e1 = slot(_episode('a', 1, 1));
      final int s1e24 = slot(_episode('b', 1, 24));
      final int s1none = slot(_unnumbered('c', 1));
      final int s2e1 = slot(_episode('d', 2, 1));
      final int s2none = slot(_unnumbered('e', 2));
      final int noSeasonE1 = slot(
        const MediaServerItem(
          id: 'f',
          name: 'f',
          type: MediaServerItemType.episode,
          seriesName: 'The Show',
          episodeNumber: 1,
        ),
      );
      final int nothing = slot(_unnumbered('g', null));
      expect(s1e1, 1 * 10000 + 1, reason: '有号的槽位口径不变（已入库行不漂移）');
      expect(s1e1 < s1e24 && s1e24 < s1none && s1none < s2e1, isTrue);
      expect(s2e1 < s2none && s2none < noSeasonE1, isTrue);
      expect(noSeasonE1 < nothing, isTrue);
      expect(
        mediaServerEpisodeSortIndex(seasonNumber: 0, episodeNumber: 3),
        3,
        reason: '特别篇（第 0 季）仍在最前',
      );
    });
  });

  const MediaServerItem series = MediaServerItem(
    id: 'show',
    name: 'The Show',
    type: MediaServerItemType.series,
  );

  late Directory root;
  late EnginePaths previousPaths;
  late FushiDatabase database;
  late VideoBookRepository repository;
  late MediaServerVideoLibrary library;
  late _CollectionBrowser browser;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fushi-ms-library-');
    previousPaths = enginePaths;
    enginePaths = FixedEnginePaths(
      documents: Directory(p.join(root.path, 'documents')),
      support: Directory(p.join(root.path, 'support')),
      temp: Directory(p.join(root.path, 'temp')),
    );
    VideoCoverMutationGate.debugResetForTesting();
    database = FushiDatabase.forTesting(NativeDatabase.memory());
    repository = VideoBookRepository(database);
    library = MediaServerVideoLibrary(
      database: database,
      repository: repository,
    );
    browser = _CollectionBrowser();
    // 整部剧（不带 SeasonId）跨两季。
    browser.episodes['show|'] = <MediaServerItem>[
      _episode('e1', 1, 1),
      _episode('e2', 1, 2),
      _episode('e3', 2, 1),
    ];
    browser.details['show'] = series;
  });

  tearDown(() async {
    await database.close();
    enginePaths = previousPaths;
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('path scheme counts as network-only and as a stream book', () {
    final String path = mediaServerVideoPath(itemId: 'e1', label: 'A: B?');
    expect(path, startsWith('media-server://e1/'));
    expect(isMediaServerVideoPath(path), isTrue);
    expect(isMediaServerVideoPath('  MEDIA-SERVER://x/y'), isTrue);
    expect(isMediaServerVideoPath('anime-source://x/y'), isFalse);
    expect(isNetworkOnlyVideoPath(path), isTrue);
  });

  test('spec round-trips and never stores the tokenised cover URL or the '
      'stale resume point', () {
    final MediaServerBookSpec spec = MediaServerBookSpec(
      serverId: 'srv',
      info: browser.toRemoteVideoInfo(_episode('e1', 1, 1)),
      workId: 'show',
    );
    final String raw = spec.encode();
    expect(raw, isNot(contains('SECRET')));
    expect(raw, isNot(contains('1234')));
    final MediaServerBookSpec back = MediaServerBookSpec.tryParse(raw)!;
    expect(back.serverId, 'srv');
    expect(back.itemId, 'e1');
    expect(back.workId, 'show');
    expect(back.info.collection?.collectionName, 'The Show');
    expect(MediaServerBookSpec.tryParse('{"kind":"anime-source"}'), isNull);
    expect(MediaServerBookSpec.tryParse('not json'), isNull);
  });

  test('add series: one stream row per episode across all seasons, adopted '
      'into the series playlist; re-adding only fills new episodes; remove '
      'deletes the rows', () async {
    expect((await library.statusOf(browser, series)).inLibrary, isFalse);
    expect(await library.addToLibrary(browser, series), 3);

    final VideoBookRow row = (await repository.getByBookUid('e2'))!;
    expect(
      isMediaServerVideoPath(rootRegistry.resolveNullable(row.videoPath)),
      isTrue,
    );
    expect(isStreamVideoBook(row), isTrue);
    final MediaCollectionRow collection = (await database
        .getMediaCollectionByNaturalKey('The Show', 'playlist'))!;
    expect(await database.getCollectionItems(collection.id), hasLength(3));
    expect((await library.statusOf(browser, series)).online, <String>{
      'e1',
      'e2',
      'e3',
    });

    expect(await library.addToLibrary(browser, series), 0);
    browser.episodes['show|'] = <MediaServerItem>[
      ...browser.episodes['show|']!,
      _episode('e4', 2, 2),
    ];
    final List<RemoteVideoInfo> added = await library.addMissing(
      browser,
      series,
    );
    expect(added.map((RemoteVideoInfo i) => i.id), <String>['e4']);

    expect(await library.removeFromLibrary(browser, series), 4);
    expect(await repository.getByBookUid('e1'), isNull);
    expect((await library.statusOf(browser, series)).inLibrary, isFalse);
  });

  test('「在库」只认本地行：整库混排关着时不连服务器、不另存加入项清单；在库的集'
      '标已看回写那台服务器', () async {
    expect(await library.addToLibrary(browser, series), 3);
    expect((await library.statusOf(browser, series)).inLibrary, isTrue);

    final PreferencesRepository prefs = PreferencesRepository(database);
    await prefs.loadFromDb();
    expect(prefs.jellyfinShowInLibrary, isFalse);
    expect(
      await resolveJellyfinLibraryClient(
        prefs: prefs,
        syncRepo: SyncRepository(database),
      ),
      isNull,
      reason: '加入媒体库的条目是本地行，不靠第二份「加入项」清单去列服务器',
    );
    expect(await database.getPref('jellyfin_library_items'), isNull);

    final _PlayedRecorder server = _PlayedRecorder();
    final List<String> resolved = <String>[];
    final WatchedMarkResult result = await setVideosWatched(
      db: database,
      tracking: LibraryFinishTracking.none,
      watched: true,
      localUids: <String>['e1', 'e2'],
      mediaServerMarker: (String serverId) async {
        resolved.add(serverId);
        return server;
      },
    );
    expect(result.localChanged, 2);
    expect(server.calls, unorderedEquals(<String>['e1:true', 'e2:true']));
    expect(resolved.toSet(), <String>{browser.serverId});
  });

  test('lib 里不再有第二份「在库」真相源（jellyfin_library_items）', () {
    final List<String> hits = <String>[
      for (final SourceFile e in dartSourcesUnder('lib'))
        if (e.text.contains('jellyfin_library_items')) e.path,
    ];
    expect(hits, isEmpty);
  });

  test('library home remove: rows map back to their work and removeWorks '
      'deletes only that work (no server needed), dropping the emptied series '
      'collection', () async {
    const MediaServerItem movie = MediaServerItem(
      id: 'm1',
      name: 'A Movie',
      type: MediaServerItemType.movie,
    );
    expect(await library.addToLibrary(browser, series), 3);
    expect(await library.addToLibrary(browser, movie), 1);

    final MediaServerLibraryWork episodeWork = mediaServerWorkOfRow(
      (await repository.getByBookUid('e3'))!,
    )!;
    expect(episodeWork, (serverId: browser.serverId, workId: 'show'));
    expect(mediaServerWorkOfRow((await repository.getByBookUid('m1'))!), (
      serverId: browser.serverId,
      workId: 'm1',
    ));

    expect(await library.removeWorks(<MediaServerLibraryWork>{episodeWork}), 3);
    for (final String uid in <String>['e1', 'e2', 'e3']) {
      expect(await repository.getByBookUid(uid), isNull);
    }
    expect(
      await database.getMediaCollectionByNaturalKey('The Show', 'playlist'),
      isNull,
      reason: '剧名合集被删空后随之删除，库页不留空卡',
    );
    expect(await repository.getByBookUid('m1'), isNotNull);
    expect(await library.removeWorks(<MediaServerLibraryWork>{episodeWork}), 0);
  });

  test('removeWorks runs afterDeleteBeforeReclaim after the rows are gone '
      '(library home unmounts cards before covers are reclaimed)', () async {
    expect(await library.addToLibrary(browser, series), 3);
    final MediaServerLibraryWork work = (
      serverId: browser.serverId,
      workId: 'show',
    );
    final List<String?> seenDuringHook = <String?>[];
    int calls = 0;
    expect(
      await library.removeWorks(
        <MediaServerLibraryWork>{work},
        afterDeleteBeforeReclaim: () async {
          calls++;
          for (final String uid in <String>['e1', 'e2', 'e3']) {
            seenDuringHook.add((await repository.getByBookUid(uid))?.bookUid);
          }
        },
      ),
      3,
    );
    expect(calls, 1);
    expect(seenDuringHook, <String?>[null, null, null], reason: '钩子在删行之后跑');
  });

  test(
    'membershipChanges fires on add and remove, not on progress writes',
    () async {
      int signals = 0;
      final StreamSubscription<void> sub = library.membershipChanges.listen(
        (_) => signals++,
      );
      addTearDown(sub.cancel);
      // 读缓存把写入带到（按 uid 增量），再让订阅回调跑完。
      Future<void> flush() async {
        await VideoLibraryProjection.of(database).current();
        await Future<void>.delayed(Duration.zero);
      }

      await flush();
      expect(signals, 0, reason: '首次加载不算变化：订阅方自己读一次当前在库状态');
      expect(await library.addToLibrary(browser, series), 3);
      await flush();
      expect(signals, greaterThan(0), reason: '加入要通知压在栈里的详情页');

      signals = 0;
      await repository.progress.putPosition(
        VideoProgressKey('e1'),
        positionMs: 42000,
        at: DateTime.now().millisecondsSinceEpoch,
      );
      await flush();
      expect(signals, 0, reason: '播放进度写入不改变在库与否，不该触发全表重读');

      expect(await library.removeFromLibrary(browser, series), 3);
      await flush();
      expect(signals, greaterThan(0), reason: '移出要通知压在栈里的详情页');
    },
  );

  test('mediaServerWorkOfRow ignores rows that are not media-server rows', () {
    final VideoBookRow local = VideoBookRow(
      bookUid: 'local',
      title: 'Local',
      videoPath: rootRegistry.toStored('C:/videos/a.mkv'),
      currentEpisode: 0,
      lastPositionMs: 0,
      importedAt: 0,
      streamSpecJson: MediaServerBookSpec(
        serverId: 'srv',
        info: browser.toRemoteVideoInfo(_episode('e1', 1, 1)),
      ).encode(),
    );
    expect(mediaServerWorkOfRow(local), isNull);
  });

  test('movie is one row keyed by itself and is not a series work', () async {
    const MediaServerItem movie = MediaServerItem(
      id: 'm1',
      name: 'A Movie',
      type: MediaServerItemType.movie,
    );
    expect(await library.addToLibrary(browser, movie), 1);
    expect((await library.statusOf(browser, movie)).online, <String>{'m1'});
    expect(await library.seriesWorksInLibrary(), isEmpty);
  });

  group('BUG-6196：按叶子 id 加入所属作品（合集详情页的远端成员）', () {
    test('集回溯到剧、整部剧入库进剧名合集；同剧其余叶子不再联网', () async {
      browser.details['e1'] = _episode('e1', 1, 1);
      browser.details['e3'] = _episode('e3', 2, 1);

      expect(
        await library.addWorksOfItems(browser, <String>['e1', 'e3', 'e1']),
        3,
      );
      // 叶子 e1 + 剧 show；e3 加完剧后已有行，跳过、不问详情。
      expect(browser.itemDetailCalls, 2);
      expect((await library.statusOf(browser, series)).online, <String>{
        'e1',
        'e2',
        'e3',
      });
      final VideoBookRow row = (await repository.getByBookUid('e3'))!;
      expect(mediaServerWorkOfRow(row), (
        serverId: browser.serverId,
        workId: 'show',
      ));
      final MediaCollectionRow collection = (await database
          .getMediaCollectionByNaturalKey('The Show', 'playlist'))!;
      expect(await database.getCollectionItems(collection.id), hasLength(3));

      // 再点一次：都已在库，不联网、不重复加。
      expect(await library.addWorksOfItems(browser, <String>['e1', 'e3']), 0);
      expect(browser.itemDetailCalls, 2);
    });

    test('电影叶子按自身入库，不去找剧', () async {
      browser.details['m1'] = const MediaServerItem(
        id: 'm1',
        name: 'A Movie',
        type: MediaServerItemType.movie,
      );
      expect(await library.addWorksOfItems(browser, <String>['m1']), 1);
      expect(browser.itemDetailCalls, 1);
      expect(mediaServerWorkOfRow((await repository.getByBookUid('m1'))!), (
        serverId: browser.serverId,
        workId: 'm1',
      ));
    });

    test('服务器取不到叶子详情时抛出、不落半截行', () async {
      await expectLater(
        library.addWorksOfItems(browser, <String>['gone']),
        throwsA(isA<StateError>()),
      );
      expect(await database.allVideoBooks(), isEmpty);
    });
  });

  test('launch rebuilds the client from the signed-in server and uses the '
      'series rows in the playlist as members', () async {
    await library.addToLibrary(browser, series);
    final MediaCollectionRow collection = (await database
        .getMediaCollectionByNaturalKey('The Show', 'playlist'))!;
    final VideoBookRow row = (await repository.getByBookUid('e2'))!;
    final launch = await buildMediaServerLaunch(
      row: row,
      database: database,
      repository: repository,
      loadConfigs: () async => <MediaServerConfig>[_FakeConfig(browser)],
      playlistCollectionId: collection.id,
    );
    expect(identical(launch.client, browser.playbackClient), isTrue);
    // 重开入口那一次取详情要标明是起播（失败留给取流直接抛，见
    // LaunchItemDetailMemo）；别处取详情不带这个标记。
    expect(browser.itemDetailCalls, 1);
    expect(browser.launchItemDetailCalls, 1);
    expect(launch.members.map((RemoteVideoInfo i) => i.id), <String>[
      'e1',
      'e2',
      'e3',
    ]);
    expect(launch.startIndex, 1);
    expect(launch.info.id, 'e2');
    // wM3vFDboGz：每一集都带自己的封面地址，不只起播那一集；多出来的几集不发请求
    // （上面钉着详情只取一次）。
    expect(launch.members.map((RemoteVideoInfo i) => i.coverUrl), <String?>[
      for (final String id in <String>['e1', 'e2', 'e3'])
        browser.coverUrl(
          MediaServerItem(
            id: id,
            name: id,
            type: MediaServerItemType.episode,
            hasCover: true,
          ),
        ),
    ]);

    await expectLater(
      buildMediaServerLaunch(
        row: row,
        database: database,
        repository: repository,
        loadConfigs: () async => const <MediaServerConfig>[],
      ),
      throwsA(isA<MediaServerLaunchUnavailable>()),
    );
  });

  test('VF5D4O_Tyx：入库后从库里起播，缺集号的集排在本季有号的集之后，同槽按条目 '
      'id 稳定（超过 32 条也不乱）', () async {
    // 服务器给的缺号集故意乱序：同槽平局只认条目身份，与 getCollectionItems /
    // 库页 / 继续观看同口径。
    final List<String> unnumberedIds = <String>[
      for (int i = 0; i < 40; i++) 'u${i.toString().padLeft(2, '0')}',
    ];
    browser.episodes['show|'] = <MediaServerItem>[
      _unnumbered('zz-no-season', null),
      for (final String id in unnumberedIds.reversed) _unnumbered(id, 1),
      _episode('e3', 2, 1),
      _episode('e2', 1, 2),
      _episode('e1', 1, 1),
    ];
    expect(await library.addToLibrary(browser, series), 44);
    final MediaCollectionRow collection = (await database
        .getMediaCollectionByNaturalKey('The Show', 'playlist'))!;
    final launch = await buildMediaServerLaunch(
      row: (await repository.getByBookUid('e2'))!,
      database: database,
      repository: repository,
      loadConfigs: () async => <MediaServerConfig>[_FakeConfig(browser)],
      playlistCollectionId: collection.id,
    );
    expect(launch.members.map((RemoteVideoInfo i) => i.id), <String>[
      'e1',
      'e2',
      ...unnumberedIds,
      'e3',
      'zz-no-season',
    ]);
    expect(launch.startIndex, 1);
  });

  test('background probe fills new episodes of in-library series and '
      'publishes them as video-episode updates', () async {
    await library.addToLibrary(browser, series);
    final _RecordingPublisher feed = _RecordingPublisher();
    Future<List<MediaServerConfig>> configs() async => <MediaServerConfig>[
      _FakeConfig(browser),
    ];

    expect(
      await runVideoLibraryUpdateProbe(
        database: database,
        feed: feed,
        loadMediaServers: configs,
      ),
      0,
    );
    expect(feed.drafts, isEmpty);

    browser.episodes['show|'] = <MediaServerItem>[
      ...browser.episodes['show|']!,
      _episode('e4', 2, 2),
    ];
    expect(
      await runVideoLibraryUpdateProbe(
        database: database,
        feed: feed,
        loadMediaServers: configs,
      ),
      1,
    );
    expect(await repository.getByBookUid('e4'), isNotNull);
    final UpdateFeedDraft draft = feed.drafts.single;
    expect(draft.kind, UpdateFeedKind.videoEpisode);
    expect(draft.title, 'The Show');
    final Map<String, Object?> detail =
        jsonDecode(draft.detailJson!) as Map<String, Object?>;
    expect(detail['bookUid'], 'e4');
    expect(detail['collectionId'], isA<int>());

    // 服务器登出：查不了就跳过，不报错也不删行。
    expect(
      await runVideoLibraryUpdateProbe(
        database: database,
        feed: feed,
        loadMediaServers: () async => const <MediaServerConfig>[],
      ),
      0,
    );
    expect(await repository.getByBookUid('e1'), isNotNull);
  });

  group('BUG-6245：服务器重建索引换 id 对账与封面自愈', () {
    test('剧集分集被服务器换 id 后对账不留重复行，迁移进度/标签/播放设置/自定义合集，'
        '且不把换 id 的老集当新集刷通知', () async {
      await library.addToLibrary(browser, series);
      final VideoProgressStore progress = VideoProgressStore.of(database);
      await progress.setWatched(
        <String>['e1'],
        watched: true,
        at: 1700000100000,
      );
      await progress.putPosition(
        const VideoProgressKey('e2'),
        positionMs: 397938,
        at: 1700000200000,
      );
      await progress.preserveDuration(const VideoProgressKey('e2'), 3200000);
      await VideoPlaybackSettingsStore(
        database,
      ).stampAudioTrack('e2', 'jpn-2', atMs: 1700000200000);
      final int tagId = await database.getOrCreateTagByName('scifi');
      await database.addTagToVideoBook('e2', tagId);
      final int customColId = await database.createMediaCollection('Favorites');
      await database.addToCollection(
        customColId,
        MediaKind.video,
        'e2',
        userIntent: true,
      );

      // 服务器重建索引：S01E01 / S01E02 换成新 id，S02E01 保留，同时新出 S02E02。
      browser.episodes['show|'] = <MediaServerItem>[
        _episode('e1_new', 1, 1),
        _episode('e2_new', 1, 2),
        _episode('e3', 2, 1),
        _episode('e4', 2, 2),
      ];
      final _RecordingPublisher feed = _RecordingPublisher();
      expect(
        await runVideoLibraryUpdateProbe(
          database: database,
          feed: feed,
          loadMediaServers: () async => <MediaServerConfig>[
            _FakeConfig(browser),
          ],
        ),
        1,
        reason: '换 id 的 2 集不是新剧集，只有真正新出的 e4 计入新增',
      );
      expect(await repository.getByBookUid('e1'), isNull);
      expect(await repository.getByBookUid('e2'), isNull);
      expect((await library.statusOf(browser, series)).online, <String>{
        'e1_new',
        'e2_new',
        'e3',
        'e4',
      });
      final MediaCollectionRow collection = (await database
          .getMediaCollectionByNaturalKey('The Show', 'playlist'))!;
      expect(
        (await database.getCollectionItems(
          collection.id,
        )).map((MediaCollectionItemRow i) => i.entryKey).toList(),
        <String>['e1_new', 'e2_new', 'e3', 'e4'],
      );

      // 进度、看完标记、片长、播放设置、标签、自定义合集全跟着迁到新行。
      final VideoBookRow e1New = (await repository.getByBookUid('e1_new'))!;
      expect(
        e1New.completedAt,
        DateTime.fromMillisecondsSinceEpoch(1700000100000),
      );
      final VideoProgress e2NewProgress = await progress.read(
        const VideoProgressKey('e2_new'),
      );
      expect(e2NewProgress.positionMs, 397938);
      expect(e2NewProgress.durationMs, 3200000);
      expect(
        (await VideoPlaybackSettingsStore(
          database,
        ).row('e2_new'))?.audioTrackId,
        'jpn-2',
      );
      expect(
        (await database.getTagsForVideoBook('e2_new')).map((t) => t.name),
        <String>['scifi'],
      );
      expect(
        (await database.getCollectionItems(
          customColId,
        )).map((MediaCollectionItemRow i) => i.entryKey),
        <String>['e2_new'],
      );

      // 更新中心只发真正新出的 e4。
      expect(feed.drafts, hasLength(1));
      final Map<String, Object?> detail =
          jsonDecode(feed.drafts.single.detailJson!) as Map<String, Object?>;
      expect(detail['bookUid'], 'e4');
    });

    test('带 TMDB 交叉 id 的剧加过指定，服务器换 id 后指定那一季照样更新', () async {
      const MediaServerItem identified = MediaServerItem(
        id: 'show',
        name: 'The Show',
        type: MediaServerItemType.series,
        providerIds: <String, String>{'Tmdb': '7'},
      );
      MediaServerItem named(String id, int number, String name) =>
          MediaServerItem(
            id: id,
            name: name,
            type: MediaServerItemType.episode,
            seriesId: 'show',
            seriesName: 'The Show',
            seasonNumber: 1,
            episodeNumber: number,
          );
      browser.details['show'] = identified;
      browser.episodes['show|'] = <MediaServerItem>[
        named('a1', 1, 'First'),
        named('a2', 2, 'Second'),
        named('a3', 3, 'Third'),
      ];
      await library.addToLibrary(browser, identified);
      final MediaCollectionRow collection = (await database
          .getMediaCollectionByNaturalKey('The Show', 'playlist'))!;
      final int workId = (await database.getVideoMetadataWorkByCollection(
        collection.id,
      ))!.id;
      Future<List<VideoMetadataEpisodeRow>> episodes() async =>
          <VideoMetadataEpisodeRow>[
            for (final VideoMetadataSeasonRow season
                in await database.getVideoMetadataSeasons(workId))
              ...await database.getVideoMetadataEpisodes(season.id),
          ];
      await database.setVideoEpisodeBindingOverride(
        'a3',
        seasonNumber: 1,
        episodeNumber: 3,
      );

      // 重建索引：全部换 id，第 3 集顺带改了集名，又新出一集。
      browser.episodes['show|'] = <MediaServerItem>[
        named('b1', 1, 'First'),
        named('b2', 2, 'Second'),
        named('b3', 3, 'Third (Remastered)'),
        named('b4', 4, 'Fourth'),
      ];
      await library.addToLibrary(browser, identified);

      expect(
        <(int, String?, String?)>[
          for (final VideoMetadataEpisodeRow row in await episodes())
            (row.episodeNumber, row.title, row.bookUid),
        ],
        <(int, String?, String?)>[
          (1, 'First', 'b1'),
          (2, 'Second', 'b2'),
          (3, 'Third (Remastered)', 'b3'),
          (4, 'Fourth', 'b4'),
        ],
      );
      final VideoMetadataEpisodeRow third = (await episodes())[2];
      expect(third.anidbMatchRating, 'userVerified');
      expect(
        (await database.getVideoMetadataProviderIdentities(
          episodeId: third.id,
        )).map((VideoMetadataProviderIdentityRow id) => id.externalId),
        <String>['jellyfin:http://srv|u1/b3'],
      );
      expect(await database.getVideoSourceScrapeRuns(), isEmpty);
    });

    test('整部剧全部集同时换 id 且合集已改名时合集不被删空；零新集刷新也能自愈缺失的'
        '各集与改名合集封面', () async {
      const MediaServerItem seriesWithCover = MediaServerItem(
        id: 'show',
        name: 'The Show',
        type: MediaServerItemType.series,
        hasCover: true,
      );
      browser.details['show'] = seriesWithCover;
      await library.addToLibrary(browser, seriesWithCover);

      final MediaCollectionRow origCol = (await database
          .getMediaCollectionByNaturalKey('The Show', 'playlist'))!;
      // 模拟用户把剧名合集改名，并清空各集与合集封面（同跨设备同步落下的状态）。
      await (database.update(
        database.mediaCollections,
      )..where((t) => t.id.equals(origCol.id))).write(
        const MediaCollectionsCompanion(
          name: Value<String>('My Renamed Show'),
          coverPath: Value<StoredPath?>(null),
        ),
      );
      for (final String uid in <String>['e1', 'e2', 'e3']) {
        await repository.clearCover(uid);
      }

      // 零新集刷新：按别名找到改名后的合集，把各集与合集封面一并补齐，且不重建旧名合集。
      expect(await library.addMissing(browser, seriesWithCover), isEmpty);
      expect(
        await database.getMediaCollectionByNaturalKey('The Show', 'playlist'),
        isNull,
        reason: '后台刷新不得给已改名的剧合集再另建一个同名旧合集',
      );
      final MediaCollectionRow healedCol = (await database
          .getMediaCollectionById(origCol.id))!;
      expect(healedCol.name, 'My Renamed Show');
      expect(
        File(rootRegistry.resolve(healedCol.coverPath!)).existsSync(),
        isTrue,
      );
      for (final String uid in <String>['e1', 'e2', 'e3']) {
        final VideoBookRow row = (await repository.getByBookUid(uid))!;
        expect(File(rootRegistry.resolve(row.coverPath!)).existsSync(), isTrue);
      }

      // 整部剧全部 3 集同时换 id：改名后的合集保持原 id 与原名，成员换成新 3 集。
      browser.episodes['show|'] = <MediaServerItem>[
        _episode('n1', 1, 1),
        _episode('n2', 1, 2),
        _episode('n3', 2, 1),
      ];
      expect(await library.addMissing(browser, seriesWithCover), isEmpty);
      final MediaCollectionRow survived = (await database
          .getMediaCollectionById(origCol.id))!;
      expect(survived.name, 'My Renamed Show');
      expect(
        (await database.getCollectionItems(
          origCol.id,
        )).map((MediaCollectionItemRow i) => i.entryKey).toList(),
        <String>['n1', 'n2', 'n3'],
      );
    });

    test('服务器分页重复返回同一条目 id 时去重不出错', () async {
      browser.episodes['show|'] = <MediaServerItem>[
        _episode('e1', 1, 1),
        _episode('e1', 1, 1),
        _episode('e2', 1, 2),
      ];
      expect(await library.addToLibrary(browser, series), 2);
      expect((await library.statusOf(browser, series)).online, <String>{
        'e1',
        'e2',
      });
    });
  });
}

class _PlayedRecorder implements RemoteVideoPlayedMark {
  final List<String> calls = <String>[];

  @override
  Future<void> setRemoteVideoPlayed(String id, {required bool played}) async {
    calls.add('$id:$played');
  }
}
