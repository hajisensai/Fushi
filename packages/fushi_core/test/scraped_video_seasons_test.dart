// 刮削绑到的季号（分栏、同集配对、下一轮季号判定都读它）：特典不算正片季，没被资料源认出过
// 的作品不算刮过。
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:test/test.dart';

void main() {
  late FushiDatabase db;

  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  /// 一部作品；[provider] 是认出它的资料源，[bound] 是 (季, 集, 文件, 评级)。
  Future<void> work(
    String title,
    String provider,
    List<(int, int, String, String?)> bound,
  ) async {
    final int workId = await db.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        collectionId: Value<int?>(await db.createMediaCollection(title)),
        mediaType: 'tv',
        title: title,
        updatedAt: 1,
      ),
    );
    await db
        .into(db.videoMetadataProviderIdentities)
        .insert(
          VideoMetadataProviderIdentitiesCompanion.insert(
            identityKey: 'work:$workId:$provider',
            workId: Value<int?>(workId),
            provider: provider,
            externalId: '$workId',
            isPrimary: const Value<bool>(true),
            updatedAt: 1,
          ),
        );
    final Map<int, int> seasonIds = <int, int>{};
    for (final (int season, int episode, String uid, String? rating) in bound) {
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: uid,
          title: uid,
          videoPath: rootRegistry.toStored('/videos/$uid.mkv'),
        ),
      );
      final int seasonId = seasonIds[season] ??= await db
          .into(db.videoMetadataSeasons)
          .insert(
            VideoMetadataSeasonsCompanion.insert(
              workId: workId,
              seasonNumber: season,
              updatedAt: 1,
            ),
          );
      await db
          .into(db.videoMetadataEpisodes)
          .insert(
            VideoMetadataEpisodesCompanion.insert(
              seasonId: seasonId,
              episodeNumber: episode,
              bookUid: Value<String?>(uid),
              anidbMatchRating: Value<String?>(rating),
              updatedAt: 1,
            ),
          );
    }
  }

  test('多绑取最小的正片季号，只绑特典的不在表里', () async {
    await work('Show', 'tmdb', <(int, int, String, String?)>[
      (0, 1, 'both', null),
      (3, 1, 'both', 'title'),
      (2, 4, 'both', null),
      (0, 2, 'special', null),
      (1, 1, 'first', null),
    ]);
    await work('Scanned', 'local', <(int, int, String, String?)>[
      (1, 1, 'scanned', null),
    ]);
    const List<String> uids = <String>['both', 'special', 'first', 'scanned'];
    const Map<String, int> seasons = <String, int>{'both': 2, 'first': 1};
    expect(await db.getScrapedVideoSeasons(uids), seasons);
    expect(await db.getAllScrapedVideoSeasons(), seasons);
    expect(await db.getScrapedVideoSeasons(<String>['first']), <String, int>{
      'first': 1,
    });
    final Map<String, List<ScrapedVideoBinding>> bindings = await db
        .getScrapedVideoBindings(uids);
    expect(
      bindings.keys,
      unorderedEquals(<String>['both', 'special', 'first']),
    );
    expect(
      bindings['both'],
      unorderedEquals(<ScrapedVideoBinding>[
        (
          season: 0,
          episode: 1,
          rating: null,
          anidbEpisodeId: null,
          anidbEpisodeNumber: null,
        ),
        (
          season: 2,
          episode: 4,
          rating: null,
          anidbEpisodeId: null,
          anidbEpisodeNumber: null,
        ),
        (
          season: 3,
          episode: 1,
          rating: 'title',
          anidbEpisodeId: null,
          anidbEpisodeNumber: null,
        ),
      ]),
    );
  });
}
