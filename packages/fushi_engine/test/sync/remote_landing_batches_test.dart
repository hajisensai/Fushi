// 首次落地整批写（perf 1223）：合集 / 标签 / 作品图谱 / 刮削资料落库的语句往返与清单大小
// 无关，每部作品一个事务：中途失败不留半截、重放续得上。只数语句，不量时间。
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/collection_sync_engine.dart';
import 'package:fushi_engine/sync/media_link_sync.dart';
import 'package:fushi_engine/sync/tag_sync.dart';
import 'package:fushi_engine/sync/video_metadata_manifest.dart';
import 'package:fushi_engine/sync/video_metadata_work_target.dart';
import 'package:test/test.dart';

import '../support/query_counter.dart';

void main() {
  (FushiDatabase, QueryCounter) openCounted() {
    final QueryCounter counter = QueryCounter();
    final FushiDatabase db = FushiDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
    addTearDown(db.close);
    return (db, counter);
  }

  /// 在一个新库上跑 [land]（规模 [n]），返回往返数。
  Future<int> tripsOf(
    int n,
    Future<void> Function(FushiDatabase db, int n) land, {
    Future<void> Function(FushiDatabase db, int n)? seed,
  }) async {
    final (FushiDatabase db, QueryCounter counter) = openCounted();
    await db.customSelect('SELECT 1').get();
    await seed?.call(db, n);
    counter.reset();
    await land(db, n);
    return counter.trips;
  }

  CollectionLocalChanges collections(int n) =>
      CollectionLocalChanges(<CollectionManifestEntry>[
        for (int c = 0; c < n; c++)
          CollectionManifestEntry(
            name: 'c$c',
            collectionType: 'collection',
            orderUpdatedAt: 7,
            members: <CollectionManifestMember>[
              for (int m = 0; m < 5; m++)
                CollectionManifestMember(
                  mediaType: 'video',
                  entryKey: 'v$c-$m',
                  sortIndex: m,
                ),
            ],
          ),
      ]);

  test('合集：首次落地的往返数与合集数、成员数无关；重放一行不写', () async {
    Future<void> land(FushiDatabase db, int n) async =>
        applyCollectionLocalChanges(db, collections(n));
    expect(await tripsOf(40, land), await tripsOf(2, land));

    final (FushiDatabase db, QueryCounter counter) = openCounted();
    await land(db, 3);
    expect(await db.getAllMediaCollections(), hasLength(3));
    expect(
      <String>[
        for (final MediaCollectionItemRow m in await db.getAllCollectionItems())
          '${m.entryKey}@${m.sortIndex}',
      ],
      <String>[
        for (int c = 0; c < 3; c++)
          for (int m = 0; m < 5; m++) 'v$c-$m@$m',
      ],
    );
    expect(
      (await db.getAllMediaCollections()).map(
        (MediaCollectionRow c) => c.sortOrder,
      ),
      <int>[0, 1, 2],
    );
    counter.reset();
    await land(db, 3);
    expect(counter.writes, isEmpty);
    expect(counter.batches, 0);
  });

  test('合集：之后的改动（移出、换序、移出墓碑）照常落下来', () async {
    final (FushiDatabase db, QueryCounter _) = openCounted();
    await applyCollectionLocalChanges(db, collections(1));
    await applyCollectionLocalChanges(
      db,
      const CollectionLocalChanges(<CollectionManifestEntry>[
        CollectionManifestEntry(
          name: 'c0',
          collectionType: 'collection',
          orderUpdatedAt: 9,
          members: <CollectionManifestMember>[
            CollectionManifestMember(
              mediaType: 'video',
              entryKey: 'v0-3',
              sortIndex: 0,
            ),
            CollectionManifestMember(
              mediaType: 'video',
              entryKey: 'v0-1',
              sortIndex: 1,
            ),
          ],
          memberTombstones: <CollectionMemberTombstone>[
            CollectionMemberTombstone(
              mediaType: 'video',
              entryKey: 'v0-0',
              removedAt: 8,
            ),
          ],
        ),
      ]),
    );
    expect(
      (await db.getAllCollectionItems()).map(
        (MediaCollectionItemRow m) => '${m.entryKey}@${m.sortIndex}',
      ),
      <String>['v0-3@0', 'v0-1@1'],
    );
    expect((await db.getAllMediaCollections()).single.orderUpdatedAt, 9);
    expect(
      (await db.getAllCollectionMemberTombstones()).single.entryKey,
      'v0-0',
    );
  });

  test('标签：读的条数与宿主数无关，没变的宿主不写', () async {
    Future<void> seed(FushiDatabase db, int n) async {
      for (int i = 0; i < n; i++) {
        await db.createMediaCollection('c$i');
      }
    }

    TagManifest manifest(int n, {int addedAt = 5}) => TagManifest(
      tags: const <TagManifestTag>[TagManifestTag(name: 't', colorValue: 3)],
      entries: <TagManifestEntry>[
        for (int i = 0; i < n; i++)
          TagManifestEntry(
            kind: TagHostKind.collection.dbValue,
            key: collectionTagWireKey('collection', 'c$i'),
            addedAt: <String, int>{'t': addedAt},
            tombstones: const <String, int>{},
            nsfw: (nsfwAt: 4, clearedAt: null),
          ),
      ],
    );

    Future<int> selects(int n) async {
      final (FushiDatabase db, QueryCounter counter) = openCounted();
      await seed(db, n);
      counter.reset();
      expect(await applyTagManifest(db, manifest(n)), n);
      return counter.selects.length;
    }

    expect(await selects(30), await selects(2));

    final (FushiDatabase db, QueryCounter counter) = openCounted();
    await seed(db, 3);
    await applyTagManifest(db, manifest(3));
    counter.reset();
    expect(await applyTagManifest(db, manifest(3)), 0);
    expect(counter.writes, isEmpty);
    expect(await applyTagManifest(db, manifest(3, addedAt: 6)), 3);
    expect((await db.getAllTags()).single.colorValue, 3);
  });

  test('作品图谱：整份落地的往返数与连接数无关，重放不写', () async {
    MediaLinkManifest links(int n) => MediaLinkManifest(
      links: <MediaLinkManifestEntry>[
        for (int i = 0; i < n; i++)
          MediaLinkManifestEntry(
            from: MediaLinkWireEndpoint(
              kind: MediaLinkKind.book.dbValue,
              key: 'a$i',
            ),
            relation: MediaLinkRelation.adaptation.dbValue,
            to: MediaLinkWireEndpoint(
              kind: MediaLinkKind.book.dbValue,
              key: 'b$i',
            ),
            source: 'manual',
            createdAt: 1,
            updatedAt: 2,
            isUserConfirmed: true,
          ),
      ],
    );
    Future<void> land(FushiDatabase db, int n) async =>
        expect(await applyMediaLinkManifest(db, links(n)), n);
    expect(await tripsOf(50, land), await tripsOf(2, land));

    final (FushiDatabase db, QueryCounter counter) = openCounted();
    await land(db, 4);
    counter.reset();
    expect(await applyMediaLinkManifest(db, links(4)), 0);
    expect(counter.writes, isEmpty);
    expect(counter.batches, 0);
  });

  VideoMetadataWorkEntry work(String uid, int episodes, {int updatedAt = 50}) =>
      VideoMetadataWorkEntry(
        key: VideoMetadataWorkKey.book(uid),
        updatedAt: updatedAt,
        lockedFields: const <String>[],
        lookup: null,
        work: VideoMetadataWork(
          provider: VideoMetadataProviderKind.tmdb,
          kind: VideoMetadataMediaKind.tv,
          title: uid,
          ids: <VideoMetadataId>[VideoMetadataId(type: 'tmdb', value: uid)],
          credits: <VideoMetadataCredit>[
            for (int i = 0; i < episodes; i++)
              VideoMetadataCredit(
                person: VideoMetadataPerson(
                  name: 'p$i',
                  ids: <VideoMetadataId>[
                    VideoMetadataId(type: 'tmdb', value: 'p$i'),
                  ],
                ),
                kind: VideoMetadataCreditKind.actor,
                roleName: 'r$i',
              ),
          ],
          seasons: <VideoMetadataSeason>[
            VideoMetadataSeason(
              seasonNumber: 1,
              title: 's1',
              episodes: <VideoMetadataEpisode>[
                for (int e = 1; e <= episodes; e++)
                  VideoMetadataEpisode(
                    seasonNumber: 1,
                    episodeNumber: e,
                    title: '$uid e$e',
                    ids: <VideoMetadataId>[
                      VideoMetadataId(type: 'tmdb', value: '$uid-$e'),
                    ],
                    images: <VideoMetadataImage>[
                      VideoMetadataImage(
                        kind: VideoMetadataImageKind.thumb,
                        url: 'https://x/$uid/$e.jpg',
                        provider: VideoMetadataProviderKind.tmdb,
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      );
  Future<void> book(FushiDatabase db, String uid) => db.upsertVideoBook(
    VideoBooksCompanion(
      bookUid: Value<String>(uid),
      title: Value<String>(uid),
      videoPath: Value<StoredPath?>(rootRegistry.toStored('D:/dl/$uid.mkv')),
    ),
  );
  Uint8List bodyOf(List<VideoMetadataWorkEntry> works) => utf8.encode(
    jsonEncode(<String, Object?>{
      'works': <Object?>[
        for (final VideoMetadataWorkEntry w in works) w.toJson(),
      ],
    }),
  );

  test('刮削资料：一部作品的往返数与集数、演职员数无关', () async {
    Future<void> land(FushiDatabase db, int n) async => expect(
      (await applyRemoteVideoMetadata(db, <VideoMetadataWorkEntry>[
        work('v', n),
      ])).applied,
      1,
    );
    Future<void> seed(FushiDatabase db, int n) => book(db, 'v');
    expect(
      await tripsOf(60, land, seed: seed),
      await tripsOf(2, land, seed: seed),
    );

    final (FushiDatabase db, QueryCounter _) = openCounted();
    await book(db, 'v');
    await land(db, 4);
    final VideoMetadataWorkRow row = (await db.getVideoMetadataWorkByBook(
      'v',
    ))!;
    expect(row.updatedAt, 50, reason: 'host 的戳与资料同一个事务落库');
    final VideoMetadataSeasonEpisodes season =
        (await db.getVideoMetadataSeasonsWithEpisodes(row.id)).single;
    expect(season.episodes, hasLength(4));
    expect(
      await db.getVideoMetadataImagesOfEpisodes(<int>[
        for (final VideoMetadataEpisodeRow e in season.episodes) e.id,
      ]),
      hasLength(4),
    );
    expect(await db.getVideoMetadataCredits(workId: row.id), hasLength(4));
  });

  test('刮削资料：同一季号来两条，只补不删时两条的集都落，整季替换时后一条说了算', () async {
    Future<List<int>> land({required bool authoritative}) async {
      final (FushiDatabase db, QueryCounter _) = openCounted();
      await book(db, 'v');
      VideoMetadataSeason season(List<int> numbers) => VideoMetadataSeason(
        seasonNumber: 1,
        title: 's1',
        episodes: <VideoMetadataEpisode>[
          for (final int n in numbers)
            VideoMetadataEpisode(
              seasonNumber: 1,
              episodeNumber: n,
              title: '$n',
            ),
        ],
      );
      await VideoMetadataDatabaseStore(db).apply(
        (await resolveMetadataWorkTarget(
          db,
          const VideoMetadataWorkKey.book('v'),
        ))!,
        VideoMetadataWork(
          provider: VideoMetadataProviderKind.anidb,
          kind: VideoMetadataMediaKind.tv,
          title: 'v',
          seasons: <VideoMetadataSeason>[
            season(<int>[1, 2]),
            season(<int>[2, 3]),
          ],
        ),
        seasonEpisodesAuthoritative: authoritative,
      );
      return <int>[
        for (final VideoMetadataEpisodeRow e
            in await db.select(db.videoMetadataEpisodes).get())
          e.episodeNumber,
      ]..sort();
    }

    expect(await land(authoritative: false), <int>[1, 2, 3]);
    expect(await land(authoritative: true), <int>[2, 3]);
  });

  test('刮削资料：中途失败的那部不留半截，其余照落；重放从没落的续上', () async {
    final (FushiDatabase db, QueryCounter _) = openCounted();
    for (final String uid in <String>['a', 'b', 'c']) {
      await book(db, uid);
    }
    // 第二部写到分集图才失败：那时作品、季、集、身份都已写过。
    await db.customStatement(
      'CREATE TRIGGER boom BEFORE INSERT ON video_metadata_images '
      "WHEN NEW.remote_url = 'https://x/b/3.jpg' "
      "BEGIN SELECT RAISE(ABORT, 'boom'); END",
    );
    final Uint8List body = bodyOf(<VideoMetadataWorkEntry>[
      for (final String uid in <String>['a', 'b', 'c']) work(uid, 3),
    ]);
    Future<(RemoteVideoMetadataApplyResult, int)> land() async {
      int errors = 0;
      final RemoteVideoMetadataLanding landing =
          await RemoteVideoMetadataLanding.open(db, body);
      try {
        expect(
          landing.works.map((RemoteVideoMetadataHead w) => w.key.bookUid),
          <String>['a', 'b', 'c'],
        );
        return (
          await landing.apply(onError: (Object _, StackTrace _) => errors++),
          errors,
        );
      } finally {
        await landing.close();
      }
    }

    final (RemoteVideoMetadataApplyResult first, int errors) = await land();
    expect((first.applied, errors), (2, 1));
    expect(await db.getVideoMetadataWorkByBook('b'), isNull);
    expect(
      await db.select(db.videoMetadataEpisodes).get(),
      hasLength(6),
      reason: 'a、c 各三集，b 一集都没留下',
    );

    await db.customStatement('DROP TRIGGER boom');
    final (RemoteVideoMetadataApplyResult second, int again) = await land();
    expect((second.applied, again), (1, 0), reason: '只补 b');
    expect(await db.select(db.videoMetadataEpisodes).get(), hasLength(9));
  });

  test('空应答体不起后台；坏应答体抛 FormatException', () async {
    final (FushiDatabase db, QueryCounter _) = openCounted();
    final RemoteVideoMetadataLanding none =
        await RemoteVideoMetadataLanding.open(db, bodyOf(const []));
    expect(none.works, isEmpty);
    expect((await none.apply()).applied, 0);
    await none.close();
    await expectLater(
      RemoteVideoMetadataLanding.open(db, utf8.encode('<html>')),
      throwsFormatException,
    );
  });
}
