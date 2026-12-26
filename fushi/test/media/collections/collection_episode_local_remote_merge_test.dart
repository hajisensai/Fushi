import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/collections/collection_episode_slot.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteCollectionMembership, RemoteVideoInfo;

/// BUG-2978 · 作品详情页同一集出两张卡（本地完整卡 + 远端只有标题的卡）。
///
/// 合集清单是跨端 union：媒体服务器按剧名把单集收养进同名本地合集（entryKey =
/// 服务器 item id），本机同一集的成员行 entryKey 是本地 bookUid——同一集两行。
/// 成员解析必须把这两行归并成一槽（本地优先、远端挂成 [remoteMirror]），
/// 集数 / 看完计数才与真实集数一致；库页走同一判据不再出远端占位卡。
void main() {
  late FushiDatabase db;
  late VideoBookRepository repo;
  late int collectionId;

  RemoteVideoInfo jellyfinEpisode(String id, int episode, {int? completedAt}) =>
      RemoteVideoInfo(
        id: id,
        title: 'Frieren S01E${episode.toString().padLeft(2, '0')} Ep $episode',
        completedAt: completedAt,
        collection: RemoteCollectionMembership(
          collectionName: 'Frieren',
          collectionType: 'playlist',
          sortIndex: 10000 + episode,
        ),
      );

  VideoBookRow localRow(String uid, String path) => VideoBookRow(
    bookUid: uid,
    title: path,
    videoPath: rootRegistry.toStored(path),
    lastPositionMs: 0,
    currentEpisode: 0,
  );

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = VideoBookRepository(db);
    collectionId = await db.createMediaCollection(
      'Frieren',
      collectionType: 'playlist',
    );
  });

  tearDown(() => db.close());

  test('远端配对先看单文件指定的季集，再看目录季号', () async {
    await db.setVideoDirectorySeason(
      rootRegistry.toStored('/anime/Frieren'),
      seasonNumber: 2,
    );
    final VideoEpisodeAssignments assignments = VideoEpisodeAssignments(
      await AssignedDirectorySeasons.load(db),
      const <String, (int, int)>{'pinned': (1, 5)},
    );
    expect(
      pairRemoteEpisodesWithLocal(
        local: <VideoBookRow>[
          localRow('pinned', '/anime/Frieren/Frieren S01E01.mkv'),
          localRow('other', '/anime/Frieren/Frieren S01E02.mkv'),
        ],
        remote: <RemoteVideoInfo>[
          jellyfinEpisode('remote5', 5),
          RemoteVideoInfo(id: 'remote2', title: 'Frieren S02E02'),
        ],
        scrapedSeasons: const <String, int>{'other': 1},
        directorySeasons: assignments,
      ),
      <String, String>{'remote5': 'pinned', 'remote2': 'other'},
    );
  });

  test('本地 1-2 集 + 媒体服务器 1-3 集 → 三槽，1/2 集本地优先且保留远端副本', () async {
    for (final int ep in <int>[1, 2]) {
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/local$ep'),
          title: Value('[Sub] Frieren - 0$ep [1080p]'),
          videoPath: Value(
            rootRegistry.toStored(
              '/anime/Frieren/[Sub] Frieren - 0$ep [1080p].mkv',
            ),
          ),
        ),
      );
    }
    for (final String key in <String>[
      'video/local1',
      'video/local2',
      'jf-1',
      'jf-2',
      'jf-3',
    ]) {
      await db.addToCollection(collectionId, MediaKind.video, key);
    }

    final List<CollectionEpisodeSlot> slots = await loadCollectionEpisodeSlots(
      repository: repo,
      collectionId: collectionId,
      loadRemoteMembers: (List<String> ids) async => <RemoteVideoInfo>[
        jellyfinEpisode('jf-1', 1, completedAt: 123),
        jellyfinEpisode('jf-2', 2),
        jellyfinEpisode('jf-3', 3),
      ],
    );

    expect(
      slots.map((CollectionEpisodeSlot s) => s.entryKey).toList(),
      <String>['video/local1', 'video/local2', 'jf-3'],
    );
    expect(slots[0].isRemote, isFalse);
    expect(slots[0].remoteMirror?.id, 'jf-1');
    expect(slots[1].remoteMirror?.id, 'jf-2');
    expect(slots[2].isRemote, isTrue);
    // 在媒体服务器上看完的那一集，归并后仍算看完。
    expect(slots[0].completed, isTrue);
    expect(slots[1].completed, isFalse);
  });

  test('远端只问本机缺的那几个成员 id；全员本地时一次都不问', () async {
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/local1'),
        title: Value('Frieren - 01'),
        videoPath: Value(
          rootRegistry.toStored('/anime/Frieren/Frieren - 01.mkv'),
        ),
      ),
    );
    for (final String key in <String>['video/local1', 'jf-2', 'jf-3']) {
      await db.addToCollection(collectionId, MediaKind.video, key);
    }
    final List<List<String>> asked = <List<String>>[];
    final List<CollectionEpisodeSlot> slots = await loadCollectionEpisodeSlots(
      repository: repo,
      collectionId: collectionId,
      loadRemoteMembers: (List<String> ids) async {
        asked.add(ids);
        return <RemoteVideoInfo>[jellyfinEpisode('jf-3', 3)];
      },
    );
    expect(asked, <List<String>>[
      <String>['jf-2', 'jf-3'],
    ], reason: '整份远端清单不该被要：成员行的 entryKey 就是远端 id');
    // 服务器上已没有的 jf-2 照旧丢弃，jf-3 占远端槽。
    expect(
      slots.map((CollectionEpisodeSlot s) => s.entryKey).toList(),
      <String>['video/local1', 'jf-3'],
    );

    final int allLocal = await db.createMediaCollection(
      'Local only',
      collectionType: 'playlist',
    );
    await db.addToCollection(allLocal, MediaKind.video, 'video/local1');
    asked.clear();
    await loadCollectionEpisodeSlots(
      repository: repo,
      collectionId: allLocal,
      loadRemoteMembers: (List<String> ids) async {
        asked.add(ids);
        return const <RemoteVideoInfo>[];
      },
    );
    expect(asked, isEmpty);
  });

  test('不同季同集号不归并；身份撞号时宁可不并', () {
    final Map<String, String> pairs = pairRemoteEpisodesWithLocal(
      local: <VideoBookRow>[
        localRow('a', '/anime/Show/Season 2/Show - 01.mkv'),
        localRow('b', '/anime/Show/Show S01E05 v1.mkv'),
        localRow('c', '/anime/Show/Show S01E05 v2.mkv'),
      ],
      remote: <RemoteVideoInfo>[
        const RemoteVideoInfo(id: 'r1', title: 'Show S01E01 Pilot'),
        const RemoteVideoInfo(id: 'r5', title: 'Show S01E05 Name'),
      ],
      scrapedSeasons: const <String, int>{},
      directorySeasons: VideoEpisodeAssignments.none,
    );
    expect(pairs, isEmpty);
  });

  test('季号只写在目录上：远端按 host 下发的分栏归并，两侧同一把键（BUG-6820）', () {
    Map<String, String> pair(String path, {String? sectionKey, int? scraped}) =>
        pairRemoteEpisodesWithLocal(
          local: <VideoBookRow>[localRow('a', path)],
          remote: <RemoteVideoInfo>[
            RemoteVideoInfo(
              id: 'r',
              title: 'Pilot',
              fileName: '[Sub] Show - 01.mkv',
              sectionKey: sectionKey,
            ),
          ],
          scrapedSeasons: <String, int>{'a': ?scraped},
          directorySeasons: VideoEpisodeAssignments.none,
        );
    const String season2 = '/anime/Show Season 2/[Sub] Show - 01.mkv';
    expect(pair(season2, sectionKey: 's2'), <String, String>{'r': 'a'});
    expect(
      pair('/anime/Show 2/[Sub] Show - 01.mkv', sectionKey: 's2'),
      <String, String>{'r': 'a'},
    );
    // host 上是第 2 季、本机是第 1 季的同号集不能并成一张卡。
    expect(pair('/anime/Show/[Sub] Show - 01.mkv', sectionKey: 's2'), isEmpty);
    // 两边都是归档目录、都刮成第 1 季：host 的分栏已经是 1，本机也按刮削结果（BUG-6463）。
    const String archive = '/anime/Best Anime S02/[Sub] Show - 01.mkv';
    expect(pair(archive, sectionKey: 's1', scraped: 1), <String, String>{
      'r': 'a',
    });
    // 都没刮过：两边都按目录名，照旧是同一把键。
    expect(pair(archive, sectionKey: 's2'), <String, String>{'r': 'a'});
    // 目录就是以作品命名的，刮削按另一套编号绑定时仍跟目录走，与 host 分栏同一判据。
    expect(pair(season2, sectionKey: 's2', scraped: 1), <String, String>{
      'r': 'a',
    });
    // 旧 host 不带分栏：照旧按文件名缺省第 1 季。
    expect(pair('/anime/Show/[Sub] Show - 01.mkv'), <String, String>{'r': 'a'});
  });

  test('详情页槽：host 与本机都把归档目录刮成第 1 季 → 一张卡，手动分栏不参与（BUG-6463）', () async {
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/local1'),
        title: const Value('Show - 01'),
        videoPath: Value(
          rootRegistry.toStored('/anime/Best Anime S02/[Sub] Show - 01.mkv'),
        ),
      ),
    );
    for (final String key in <String>['video/local1', 'host-1']) {
      await db.addToCollection(collectionId, MediaKind.video, key);
    }
    final int workId = await db.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        collectionId: Value(collectionId),
        mediaType: 'tv',
        title: 'Show',
        updatedAt: 1,
      ),
    );
    await db.customStatement(
      'INSERT INTO video_metadata_provider_identities '
      '(identity_key, work_id, provider, external_id, is_primary, updated_at) '
      "VALUES ('work:$workId:tmdb', $workId, 'tmdb', '7', 1, 1)",
    );
    final int seasonId = await db
        .into(db.videoMetadataSeasons)
        .insert(
          VideoMetadataSeasonsCompanion.insert(
            workId: workId,
            seasonNumber: 1,
            updatedAt: 1,
          ),
        );
    await db
        .into(db.videoMetadataEpisodes)
        .insert(
          VideoMetadataEpisodesCompanion.insert(
            seasonId: seasonId,
            episodeNumber: 1,
            bookUid: const Value('video/local1'),
            updatedAt: 1,
          ),
        );
    // 用户把本机这一集拖进第 3 栏：说的是摆在哪，不是哪一集。
    await db.setVideoCollectionSectionOverrides(<String>['video/local1'], 's3');
    final List<CollectionEpisodeSlot> slots = await loadCollectionEpisodeSlots(
      repository: repo,
      collectionId: collectionId,
      loadRemoteMembers: (List<String> ids) async => const <RemoteVideoInfo>[
        RemoteVideoInfo(
          id: 'host-1',
          title: 'Pilot',
          fileName: '[Sub] Show - 01.mkv',
          sectionKey: 's1',
        ),
      ],
    );
    expect(slots, hasLength(1));
    expect(slots.single.remoteMirror?.id, 'host-1');
  });

  test('库页口径：按合集分桶判重，不在合集里的远端条目不判', () {
    final Map<String, int> collectionOf = <String, int>{
      'l1': 7,
      'r1': 7,
      'r2': 7,
      // r9 与 l1 同集号但不在同一合集。
      'r9': 8,
    };
    final Set<String> mirrored = remoteEpisodesMirroredLocally(
      local: <VideoBookRow>[localRow('l1', '/anime/Show/Show - 01.mkv')],
      remote: <RemoteVideoInfo>[
        const RemoteVideoInfo(id: 'r1', title: 'Show S01E01 A'),
        const RemoteVideoInfo(id: 'r2', title: 'Show S01E02 B'),
        const RemoteVideoInfo(id: 'r9', title: 'Show S01E01 A'),
        const RemoteVideoInfo(id: 'loose', title: 'Show S01E01 A'),
      ],
      scrapedSeasons: const <String, int>{},
      directorySeasons: VideoEpisodeAssignments.none,
      collectionOfEntry: (String key) => collectionOf[key],
    );
    expect(mirrored, <String>{'r1'});
  });
}
