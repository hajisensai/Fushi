import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/downloads/subscription_episodes.dart';
import 'package:fushi_core/fushi_core.dart';

/// 订阅页的季集事实（[loadSubscriptionSeasonFacts]）：整批读，语句数与订阅数无关；
/// 作品先按刮削源身份认，认不出再按入库到的合集。
void main() {
  late _SelectCounter counter;
  late FushiDatabase db;

  setUp(() {
    counter = _SelectCounter();
    db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory().interceptWith(counter)),
    );
  });
  tearDown(() => db.close());

  Future<int> work(
    String title, {
    int? collectionId,
    String? externalId,
    List<int> seasons = const <int>[1],
  }) async {
    final int workId = await db
        .into(db.videoMetadataWorks)
        .insert(
          VideoMetadataWorksCompanion.insert(
            collectionId: Value<int?>(collectionId),
            // 作品行必须且只能归属一处。
            bookUid: Value<String?>(collectionId == null ? title : null),
            mediaType: 'tv',
            title: title,
            updatedAt: 1,
          ),
        );
    if (externalId != null) {
      await db
          .into(db.videoMetadataProviderIdentities)
          .insert(
            VideoMetadataProviderIdentitiesCompanion.insert(
              identityKey: 'work:$workId:anilist',
              workId: Value<int?>(workId),
              provider: 'anilist',
              externalId: externalId,
              updatedAt: 1,
            ),
          );
    }
    for (final int number in seasons) {
      final int seasonId = await db
          .into(db.videoMetadataSeasons)
          .insert(
            VideoMetadataSeasonsCompanion.insert(
              workId: workId,
              seasonNumber: number,
              episodeCount: Value<int?>(10 + number),
              updatedAt: 1,
            ),
          );
      await db
          .into(db.videoMetadataEpisodes)
          .insert(
            VideoMetadataEpisodesCompanion.insert(
              seasonId: seasonId,
              episodeNumber: number,
              title: Value<String?>(title),
              airDate: const Value<String?>('2026-08-01'),
              updatedAt: 1,
            ),
          );
    }
    return workId;
  }

  Future<int> collection(String name) => db
      .into(db.mediaCollections)
      .insert(MediaCollectionsCompanion.insert(name: name, createdAt: 1));

  test('身份优先、其次合集；电影与没有这一季的不出现', () async {
    final int owned = await collection('owned');
    await work('by identity', externalId: '100', seasons: <int>[1, 2]);
    await work('by collection', collectionId: owned, seasons: <int>[3]);

    final Map<String, SubscriptionSeasonFacts> facts =
        await loadSubscriptionSeasonFacts(db, <VideoDownloadSubscriptionRow>[
          _subscription('identity', externalId: '100', season: 2),
          _subscription(
            'identity-wins',
            externalId: '100',
            collectionId: owned,
            season: null,
          ),
          _subscription(
            'collection',
            externalId: 'unknown',
            collectionId: owned,
            season: 3,
          ),
          _subscription('no-identity', collectionId: owned, season: 3),
          _subscription('movie', externalId: '100', mediaKind: 'movie'),
          _subscription('wrong-season', externalId: '100', season: 9),
          _subscription('unscraped', externalId: 'unknown'),
        ]);

    expect(
      <String, String>{
        for (final MapEntry<String, SubscriptionSeasonFacts> f in facts.entries)
          f.key:
              '共 ${f.value.episodeCount} 集，有 ${f.value.episodes.keys.join()}',
      },
      <String, String>{
        'identity': '共 12 集，有 2',
        'identity-wins': '共 11 集，有 1',
        'collection': '共 13 集，有 3',
        'no-identity': '共 13 集，有 3',
      },
    );
    final SubscriptionEpisodeFact episode = facts['identity']!.episodes[2]!;
    expect(episode.airDate, '2026-08-01');
    expect(episode.inLibrary, isFalse);
  });

  test('查询条数不随订阅数增长；没有剧集订阅时不查库', () async {
    for (int i = 0; i < 12; i++) {
      await work('identity $i', externalId: '$i');
      await work('collection $i', collectionId: await collection('c$i'));
    }
    final List<int> collectionIds = <int>[
      for (final MediaCollectionRow row
          in await db.select(db.mediaCollections).get())
        row.id,
    ];
    Future<int> selectsFor(int count) async {
      counter.selects = 0;
      final Map<String, SubscriptionSeasonFacts> facts =
          await loadSubscriptionSeasonFacts(db, <VideoDownloadSubscriptionRow>[
            for (int i = 0; i < count; i++) ...<VideoDownloadSubscriptionRow>[
              _subscription('i$i', externalId: '$i'),
              _subscription('c$i', collectionId: collectionIds[i]),
            ],
          ]);
      expect(facts, hasLength(count * 2));
      return counter.selects;
    }

    final int one = await selectsFor(1);
    expect(await selectsFor(12), one);

    counter.selects = 0;
    expect(
      await loadSubscriptionSeasonFacts(db, <VideoDownloadSubscriptionRow>[
        _subscription('movie', externalId: '1', mediaKind: 'movie'),
      ]),
      isEmpty,
    );
    expect(counter.selects, 0);
  });
}

final class _SelectCounter extends QueryInterceptor {
  int selects = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    selects++;
    return super.runSelect(executor, statement, args);
  }
}

VideoDownloadSubscriptionRow _subscription(
  String id, {
  String? externalId,
  int? collectionId,
  int? season = 1,
  String mediaKind = 'tv',
}) => VideoDownloadSubscriptionRow(
  subscriptionId: id,
  resourceProvider: 'nyaa:default',
  metadataProvider: externalId == null ? null : 'anilist',
  externalId: externalId,
  mediaKind: mediaKind,
  discoveryCategory: 'anime',
  title: id,
  season: season,
  searchQuery: id,
  filterJson: '{}',
  mode: 'ongoing',
  backendKind: 'embedded',
  fingerprint: 'embedded-test',
  category: 'fushi-video',
  collectionId: collectionId,
  organizationPolicy: 'library',
  subtitlePolicy: 'bestEffort',
  enabled: true,
  retryCount: 0,
  createdAt: 1,
  updatedAt: 1,
);
