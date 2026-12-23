// 占位作品批量建档与逐部 `apply` 的结果相同。
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_database_store.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:test/test.dart';

typedef _Work = ({VideoSourceScrapeWork work, VideoMetadataWork metadata});

VideoMetadataWork _metadata(String title, List<(int, int, String)> episodes) =>
    VideoMetadataWork(
      provider: VideoMetadataProviderKind.local,
      kind: episodes.isEmpty
          ? VideoMetadataMediaKind.movie
          : VideoMetadataMediaKind.tv,
      title: title,
      seasons: <VideoMetadataSeason>[
        for (final int s in <int>{for (final e in episodes) e.$1})
          VideoMetadataSeason(
            seasonNumber: s,
            title: 'Season $s',
            episodeCount: episodes.where((e) => e.$1 == s).length,
            episodes: <VideoMetadataEpisode>[
              for (final (int season, int number, String t) in episodes)
                if (season == s)
                  VideoMetadataEpisode(
                    seasonNumber: season,
                    episodeNumber: number,
                    title: t,
                  ),
            ],
          ),
      ],
    );

void main() {
  /// 同一份库：普通合集、已有旧刮削行的合集、成员自己有作品的合集（要升格）、同一集两个
  /// 文件的合集、文件从前绑在别的作品分集上的合集、单片。
  Future<List<String>> run(
    Future<List<int>> Function(VideoMetadataDatabaseStore, List<_Work>) write,
  ) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    try {
      Future<VideoBookRow> book(String name) async {
        await db.upsertVideoBook(
          VideoBooksCompanion(
            bookUid: Value<String>(name),
            title: Value<String>(name),
            videoPath: Value<StoredPath?>(
              rootRegistry.toStored('D:/v/$name.mkv'),
            ),
          ),
        );
        return (await db.getVideoBookByBookUid(name))!;
      }

      final List<_Work> works = <_Work>[];
      Future<int> show(String name, List<String> files) async {
        final int id = await db.createMediaCollection(
          name,
          collectionType: 'playlist',
        );
        final List<VideoBookRow> members = <VideoBookRow>[];
        final List<(int, int, String)> episodes = <(int, int, String)>[];
        for (final String file in files) {
          final VideoBookRow row = await book('$name $file');
          await db.addToCollection(id, MediaKind.video, row.bookUid);
          members.add(row);
          final RegExpMatch m = RegExp(r'S(\d+)E(\d+)').firstMatch(file)!;
          episodes.add((int.parse(m[1]!), int.parse(m[2]!), row.title));
        }
        works.add((
          work: VideoSourceScrapeWork(
            source: null,
            title: name,
            members: members,
            collection: await db.getMediaCollectionById(id),
          ),
          metadata: _metadata(name, episodes),
        ));
        return id;
      }

      await show('Plain', <String>['S01E01', 'S01E02', 'S02E01']);
      final int scraped = await show('Scraped', <String>['S01E01', 'S01E02']);
      await db.upsertCollectionScrapeMeta(
        CollectionScrapeMetaCompanion.insert(
          collectionId: Value<int>(scraped),
          source: 'bangumi',
          subjectId: '1',
          title: 'Kept',
          scrapedAt: DateTime(2020),
        ),
      );
      await db.upsertVideoScrapeMeta(
        VideoScrapeMetaCompanion.insert(
          bookUid: 'Scraped S01E01',
          source: 'bangumi',
          subjectId: '2',
          title: 'Kept episode',
          scrapedAt: DateTime(2020),
        ),
      );
      await show('Promoted', <String>['S01E01', 'S01E02']);
      await db.upsertVideoMetadataWork(
        VideoMetadataWorksCompanion.insert(
          bookUid: const Value<String?>('Promoted S01E01'),
          mediaType: 'tv',
          title: 'Old',
          lockedFields: const Value<String?>('title'),
          updatedAt: 1,
        ),
      );
      await show('Dup', <String>['S01E01 [720p]', 'S01E01 [1080p]']);
      await show('Rebound', <String>['S01E01']);
      final VideoBookRow elsewhere = await book('elsewhere');
      final int oldWork = await db.upsertVideoMetadataWork(
        VideoMetadataWorksCompanion.insert(
          bookUid: Value<String?>(elsewhere.bookUid),
          mediaType: 'tv',
          title: 'Elsewhere',
          updatedAt: 1,
        ),
      );
      final int oldSeason = await db.upsertVideoMetadataSeason(
        VideoMetadataSeasonsCompanion.insert(
          workId: oldWork,
          seasonNumber: 1,
          updatedAt: 1,
        ),
      );
      await db.upsertVideoMetadataEpisode(
        VideoMetadataEpisodesCompanion.insert(
          seasonId: oldSeason,
          bookUid: const Value<String?>('Rebound S01E01'),
          episodeNumber: 9,
          updatedAt: 1,
        ),
      );
      // 剧集合集里放着一部自己刮好的剧场版：它的作品不归合集。
      final int mixed = await show('Mixed', <String>['S01E01', 'S01E02']);
      final VideoBookRow special = await book('Mixed The Movie');
      await db.addToCollection(mixed, MediaKind.video, special.bookUid);
      await db.upsertVideoMetadataWork(
        VideoMetadataWorksCompanion.insert(
          bookUid: Value<String?>(special.bookUid),
          mediaType: 'movie',
          title: 'Scraped movie',
          updatedAt: 1,
        ),
      );
      final VideoBookRow movie = await book('Movie');
      works.add((
        work: VideoSourceScrapeWork(
          source: null,
          title: 'Movie',
          members: <VideoBookRow>[movie],
        ),
        metadata: _metadata('Movie', const <(int, int, String)>[]),
      ));

      final List<int> ids = await write(VideoMetadataDatabaseStore(db), works);
      final Map<int, String> titleById = <int, String>{
        for (final VideoMetadataWorkRow w
            in await db.getAllVideoMetadataWorks())
          w.id: '${w.collectionId}/${w.bookUid}/${w.title}/${w.mediaType}',
      };
      expect(ids.map((int id) => titleById[id]), everyElement(isNotNull));
      final Map<int, String> seasonById = <int, String>{
        for (final VideoMetadataSeasonRow s
            in await db.getAllVideoMetadataSeasons())
          s.id:
              '${titleById[s.workId]} S${s.seasonNumber} ${s.title} '
              '${s.episodeCount}',
      };
      return <String>[
        for (final int id in ids) 'id ${titleById[id]}',
        ...<String>[
          for (final String w in titleById.values) 'work $w',
          for (final String s in seasonById.values) 'season $s',
          for (final VideoMetadataEpisodeRow e
              in await db.getAllVideoMetadataEpisodes())
            'episode ${seasonById[e.seasonId]} E${e.episodeNumber} '
                '${e.bookUid} ${e.title}',
          for (final VideoScrapeMetaRow m in await db.getAllVideoScrapeMeta())
            'meta ${m.bookUid} ${m.source} ${m.subjectId} ${m.title} '
                '${m.episodeNumber} ${m.episodeCount}',
          for (final CollectionScrapeMetaRow m
              in await db.getAllCollectionScrapeMeta())
            'collection ${m.collectionId} ${m.source} ${m.subjectId} '
                '${m.title} ${m.episodeCount} ${m.tagsJson} ${m.infoboxJson}',
          for (final VideoBookRow b in await db.allVideoBooks())
            'book ${b.bookUid} ${b.title}',
        ]..sort(),
      ];
    } finally {
      await db.close();
    }
  }

  test('批量建档与逐部 apply 落下同样的行', () async {
    final List<String> oneByOne = await run((
      VideoMetadataDatabaseStore store,
      List<_Work> works,
    ) async {
      final List<int> ids = <int>[];
      for (final (:work, :metadata) in works) {
        ids.add(
          (await store.apply(
            work,
            metadata,
            preserveExistingLegacyProjection: true,
            seasonEpisodesAuthoritative: metadata.seasons.isNotEmpty,
          )).workId,
        );
      }
      return ids;
    });
    expect(
      await run(
        (VideoMetadataDatabaseStore store, List<_Work> works) =>
            store.applyPlaceholders(works),
      ),
      oneByOne,
    );
    expect(
      oneByOne,
      contains('work null/Mixed The Movie/Scraped movie/movie'),
      reason: '自成一部作品的成员，资料原样留着',
    );
  });

  test('重刮：这一轮没带身份 / 演职员 / 图的分集，旧行清掉', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('b'),
        title: const Value<String>('b'),
        videoPath: Value<StoredPath?>(
          rootRegistry.toStored('D:/v/b S01E01.mkv'),
        ),
      ),
    );
    final VideoSourceScrapeWork work = VideoSourceScrapeWork(
      source: null,
      title: 'b',
      members: <VideoBookRow>[(await db.getVideoBookByBookUid('b'))!],
    );
    VideoMetadataWork scraped(bool rich) => VideoMetadataWork(
      provider: VideoMetadataProviderKind.tmdb,
      kind: VideoMetadataMediaKind.tv,
      title: 'b',
      seasons: <VideoMetadataSeason>[
        VideoMetadataSeason(
          seasonNumber: 1,
          title: 'S1',
          episodes: <VideoMetadataEpisode>[
            for (int i = 1; i <= 2; i++)
              VideoMetadataEpisode(
                seasonNumber: 1,
                episodeNumber: i,
                title: 'e$i',
                ids: <VideoMetadataId>[
                  if (rich || i == 2)
                    VideoMetadataId(type: 'tmdb', value: '$i'),
                ],
              ),
          ],
        ),
      ],
    );
    final VideoMetadataDatabaseStore store = VideoMetadataDatabaseStore(db);
    final PersistedVideoMetadata first = await store.apply(work, scraped(true));
    Future<List<int>> identities() async => <int>[
      for (int i = 1; i <= 2; i++)
        (await db.getVideoMetadataProviderIdentities(
          episodeId: first.episodeIds[(1, i)],
        )).length,
    ];
    expect(await identities(), <int>[1, 1]);
    await store.apply(work, scraped(false));
    expect(await identities(), <int>[0, 1]);
  });
}
