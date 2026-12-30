import 'package:drift/drift.dart' show Insertable, Table, TableInfo, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/downloads/subscription_episodes.dart';
import 'package:fushi_core/fushi_core.dart';

/// [loadSubscriptionSeasonFacts]：先按订阅自带的资料源身份找作品，再按入库合集找，只取
/// 订阅的那一季。
void main() {
  late FushiDatabase db;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    // 只造资料表的行，不造合集 / 视频行。
    await db.customStatement('PRAGMA foreign_keys = OFF');
  });
  tearDown(() => db.close());

  Future<int> put<T extends Table, D>(
    TableInfo<T, D> table,
    Insertable<D> row,
  ) => db.into(table).insert(row);

  Future<int> work(String title, {int? collectionId}) => put(
    db.videoMetadataWorks,
    VideoMetadataWorksCompanion.insert(
      collectionId: Value<int?>(collectionId),
      bookUid: Value<String?>(collectionId == null ? title : null),
      mediaType: 'tv',
      title: title,
      updatedAt: 1,
    ),
  );

  Future<void> season(int workId, int number, List<int> episodes) async {
    final int id = await put(
      db.videoMetadataSeasons,
      VideoMetadataSeasonsCompanion.insert(
        workId: workId,
        seasonNumber: number,
        updatedAt: 1,
      ),
    );
    for (final int episode in episodes) {
      await put(
        db.videoMetadataEpisodes,
        VideoMetadataEpisodesCompanion.insert(
          seasonId: id,
          episodeNumber: episode,
          bookUid: Value<String?>(episode == 1 ? 'book-$id' : null),
          updatedAt: 1,
        ),
      );
    }
  }

  VideoDownloadSubscriptionRow subscription(
    String id, {
    String? externalId,
    int? collectionId,
    int? season,
    String mediaKind = 'tv',
  }) => VideoDownloadSubscriptionRow(
    subscriptionId: id,
    resourceProvider: 'fixture',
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
    fingerprint: 'fixture',
    category: 'fushi-video',
    collectionId: collectionId,
    organizationPolicy: 'library',
    subtitlePolicy: 'bestEffort',
    enabled: true,
    retryCount: 0,
    createdAt: 1,
    updatedAt: 1,
  );

  test('身份优先、合集兜底，只取订阅的那一季', () async {
    final int named = await work('named');
    await put(
      db.videoMetadataProviderIdentities,
      VideoMetadataProviderIdentitiesCompanion.insert(
        identityKey: 'named',
        workId: Value<int?>(named),
        provider: 'anilist',
        externalId: '100',
        updatedAt: 1,
      ),
    );
    await season(named, 1, <int>[1, 2]);
    await season(named, 2, <int>[1, 2, 3]);
    final int collected = await work('collected', collectionId: 7);
    await season(collected, 1, <int>[1]);

    final Map<String, SubscriptionSeasonFacts> facts =
        await loadSubscriptionSeasonFacts(db, <VideoDownloadSubscriptionRow>[
          subscription('second', externalId: '100', collectionId: 7, season: 2),
          subscription('fallback', externalId: 'unknown', collectionId: 7),
          subscription('no-season', externalId: '100', season: 9),
          subscription('movie', externalId: '100', mediaKind: 'movie'),
          subscription('unscraped'),
        ]);

    expect(facts.keys, unorderedEquals(<String>['second', 'fallback']));
    expect(facts['second']!.episodes.keys, <int>[1, 2, 3]);
    expect(facts['second']!.episodes[1]!.inLibrary, isTrue);
    expect(facts['second']!.episodes[2]!.inLibrary, isFalse);
    expect(facts['fallback']!.episodes.keys, <int>[1]);
  });
}
