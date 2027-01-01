import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/acquisition/host_video_acquisition_assembly.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_identity.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/download/video_library_presence.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:test/test.dart';

final VideoMediaReference _wholeShow = VideoMediaReference(
  providerId: 'tmdb',
  mediaId: '900',
  mediaKind: VideoMetadataMediaKind.tv,
  discoveryCategory: VideoDiscoveryCategory.anime,
  title: 'Show',
);

/// 同一部作品在别的资料源身份下下过的集也算已有（BUG-6822 复核）。
void main() {
  late FushiDatabase db;
  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  /// 下好第 [episode] 集的任务。[jobSeason] 是任务要的季，[season] 是整理器放进的季，[files] 是
  /// 种子里的文件 → (季, 集)。
  Future<void> addJob(
    String provider,
    String externalId,
    int episode, {
    int? jobSeason,
    Map<String, (int, int)>? files,
  }) async {
    final String id = '$provider-$episode';
    await db.upsertVideoDownloadJob(
      VideoDownloadJobsCompanion.insert(
        jobId: id,
        resourceProvider: 'other',
        selectedResourceId: id,
        metadataProvider: Value<String?>(provider),
        externalId: Value<String?>(externalId),
        mediaKind: 'tv',
        title: 'Show',
        season: Value<int?>(jobSeason),
        backendKind: 'embedded',
        fingerprint: 'fp',
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    for (final MapEntry<String, (int, int)> file
        in (files ??
                <String, (int, int)>{
                  '[Sub] Show - 0$episode.mkv': (1, episode),
                })
            .entries) {
      await db.upsertVideoDownloadJobFile(
        VideoDownloadJobFilesCompanion.insert(
          jobId: id,
          originalRelativePath: file.key,
          currentRelativePath: file.key,
          kind: const Value<String>('video'),
          season: Value<int?>(file.value.$1),
          episode: Value<int?>(file.value.$2),
          createdAt: 1,
          updatedAt: 1,
        ),
      );
    }
  }

  final VideoMediaReference reference = VideoMediaReference(
    providerId: 'anilist',
    mediaId: '11',
    mediaKind: VideoMetadataMediaKind.tv,
    discoveryCategory: VideoDiscoveryCategory.anime,
    title: 'Show',
    tmdbId: 900,
    externalIds: const <String, String>{'mal': '22'},
  );

  Future<Set<String>> managed(VideoMediaReference reference) async =>
      (await resolveVideoLibraryPresence(
        db,
        metadataProvider: reference.providerId,
        externalId: reference.mediaId,
        sameWorkIdentities: videoDiscoverySameScopeIdentities(reference),
        mediaKind: reference.mediaKind,
      )).managedEpisodeKeys;

  test('还没入库：同样一季一个 id 的身份算同一部，整部剧的 id 不算', () async {
    await addJob('mal', '22', 1);
    await addJob('tmdb', '900', 2);
    expect(
      videoDiscoverySameScopeIdentities(reference),
      <({String provider, String externalId})>{
        (provider: 'anilist', externalId: '11'),
        (provider: 'mal', externalId: '22'),
      },
    );
    expect(await managed(reference), <String>{
      'S01E01',
    }, reason: '续作条目也带着整部剧的 TMDB id，那边的第 1 季不是它的集');
  });

  /// 刮好的作品，身份是 AniList 11 加补充资料带来的整部剧 TMDB 900；[primary] 是主源。
  Future<void> addWork({
    required String primary,
    String title = 'Show',
    Map<int, String?> seasons = const <int, String?>{},
    String? seasonProvider,
  }) async {
    final int workId = await db.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        collectionId: Value<int?>(
          await db.createMediaCollection(title, collectionType: 'playlist'),
        ),
        mediaType: 'tv',
        title: title,
        updatedAt: 1,
      ),
    );
    await db.replaceVideoMetadataProviderIdentities(
      workId: workId,
      identities: <VideoMetadataProviderIdentitiesCompanion>[
        for (final (String provider, String id) in <(String, String)>[
          ('anilist', '11'),
          ('mal', '22'),
          ('tmdb', '900'),
        ])
          VideoMetadataProviderIdentitiesCompanion.insert(
            identityKey: 'work:$workId:$provider',
            provider: provider,
            externalId: id,
            isPrimary: Value<bool>(provider == primary),
            updatedAt: 1,
          ),
      ],
    );
    await db
        .replaceVideoMetadataSeasons(workId, <VideoMetadataSeasonsCompanion>[
          for (final int season in seasons.keys)
            VideoMetadataSeasonsCompanion.insert(
              workId: workId,
              seasonNumber: season,
              updatedAt: 1,
            ),
        ]);
    for (final VideoMetadataSeasonRow row in await db.getVideoMetadataSeasons(
      workId,
    )) {
      if (seasons[row.seasonNumber] case final String entry) {
        await db.replaceVideoMetadataProviderIdentities(
          seasonId: row.id,
          identities: <VideoMetadataProviderIdentitiesCompanion>[
            VideoMetadataProviderIdentitiesCompanion.insert(
              identityKey: 'season:${row.id}',
              seasonId: Value<int?>(row.id),
              provider: seasonProvider ?? primary,
              externalId: entry,
              updatedAt: 1,
            ),
          ],
        );
      }
    }
  }

  test('已经入库：续作条目带着整部剧的 id，那边的第 1 季仍不是它的集', () async {
    await addJob('mal', '22', 1);
    await addJob('tmdb', '900', 2);
    await addWork(primary: 'anilist');
    // 订阅自己只知道 AniList 的 id，MAL 的从库里的作品补上。
    final VideoMediaReference known = VideoMediaReference(
      providerId: 'anilist',
      mediaId: '11',
      mediaKind: VideoMetadataMediaKind.tv,
      discoveryCategory: VideoDiscoveryCategory.anime,
      title: 'Show',
    );
    expect(await managed(known), <String>{'S01E01'});
  });

  test('已经入库：要的就是整部剧，整部剧 id 下的任务算', () async {
    await addJob('mal', '22', 1);
    await addJob('tmdb', '900', 2);
    await addWork(primary: 'tmdb');
    expect(await managed(_wholeShow), <String>{'S01E02'});
  });

  test('要的是整部剧，在途任务挂在某一季自己的条目下：按那一季算已有', () async {
    await addJob(
      'anidb',
      '502',
      4,
      files: <String, (int, int)>{'[Sub] Show 2nd Season - 04.mkv': (1, 4)},
    );
    await addJob('anidb', '999', 7);
    await addWork(
      primary: 'tmdb',
      seasonProvider: 'anidb',
      seasons: <int, String?>{1: '501', 2: '502'},
    );
    expect(await managed(_wholeShow), <String>{
      'S02E04',
    }, reason: '集号是第 2 季条目自己的；别的作品的条目不算');
  });

  test('一个条目记在两季上：说不出是哪一季，不算', () async {
    await addJob('anidb', '502', 4);
    await addWork(
      primary: 'tmdb',
      seasonProvider: 'anidb',
      seasons: <int, String?>{1: '502', 2: '502'},
    );
    expect(await managed(_wholeShow), isEmpty);
  });

  group('任务里的文件没写季号，算哪一季已有', () {
    test('整部剧要的是第 3 季：第 1 季同集号不算', () async {
      await addJob(
        'tmdb',
        '900',
        1,
        jobSeason: 3,
        files: <String, (int, int)>{'[Sub] Show Arc - 01.mkv': (3, 1)},
      );
      expect(await managed(_wholeShow), <String>{'S03E01'});
    });

    test('整部剧叫 Babylon 5、要的是第 3 季：末尾的数字不是季号，也不算第 1 季', () async {
      await addJob(
        'tmdb',
        '900',
        1,
        jobSeason: 3,
        files: <String, (int, int)>{'[Sub] Babylon 5 - 01.mkv': (3, 1)},
      );
      expect(
        (await resolveVideoLibraryPresence(
          db,
          metadataProvider: 'tmdb',
          externalId: '900',
          mediaKind: VideoMetadataMediaKind.tv,
          mainTitles: const <String>['Babylon 5'],
        )).managedEpisodeKeys,
        <String>{'S03E01'},
      );
    });

    for (final String provider in <String>['tmdb', 'anilist']) {
      test('多季合集包的季号写在目录上（$provider）：第 1 季不算', () async {
        await addJob(
          provider,
          provider == 'tmdb' ? '900' : '11',
          1,
          files: <String, (int, int)>{
            'Show/Season 2/Show - 01.mkv': (2, 1),
            'Show/Season 3/Show - 01.mkv': (3, 1),
          },
        );
        expect(
          await managed(provider == 'tmdb' ? _wholeShow : reference),
          <String>{'S02E01', 'S03E01'},
        );
      });
    }

    test('只有一个目录的包，目录名不定季：照缺省放的，按第 1 季算', () async {
      await addJob(
        'tmdb',
        '900',
        1,
        files: <String, (int, int)>{'Show S2/Show - 01.mkv': (1, 1)},
      );
      expect(await managed(_wholeShow), <String>{'S01E01'});
    });

    test('一季一个条目：条目现在认得出是第 2 季，当初按第 1 季放的那集也算第 2 季的', () async {
      await addJob(
        'anilist',
        '11',
        1,
        jobSeason: 1,
        files: <String, (int, int)>{'[Sub] Second Arc - 01.mkv': (1, 1)},
      );
      await addWork(
        primary: 'anilist',
        title: 'Second Arc',
        seasons: const <int, String?>{1: '10', 2: '11'},
      );
      expect(await managed(reference), <String>{'S01E01', 'S02E01'});
    });

    test('订阅派的任务，季是发布编号换算出来的（Show - 15 是 S02E03）：照换算后的算', () async {
      await addJob(
        'tmdb',
        '900',
        15,
        jobSeason: 2,
        files: <String, (int, int)>{'[Sub] Show - 15.mkv': (2, 15)},
      );
      await addWork(
        primary: 'tmdb',
        seasons: const <int, String?>{1: null, 2: null},
      );
      final VideoMetadataWorkRow work = (await db
          .getVideoMetadataWorkByProviderIdentities(
            const <({String provider, String externalId})>[
              (provider: 'tmdb', externalId: '900'),
            ],
          ))!;
      for (final VideoMetadataSeasonRow season
          in await db.getVideoMetadataSeasons(work.id)) {
        // 第 1 季 12 集，第 2 季从发布组的第 13 集起。
        final int offset = season.seasonNumber == 1 ? 0 : 12;
        final int episodes = season.seasonNumber == 1 ? 12 : 2;
        for (int e = 1; e <= episodes; e++) {
          final String uid = 'show-${offset + e}';
          await db.upsertVideoBook(
            VideoBooksCompanion(
              bookUid: Value<String>(uid),
              title: Value<String>(uid),
              videoPath: Value<StoredPath?>(
                rootRegistry.toStored('/v/[Sub] Show - ${offset + e}.mkv'),
              ),
            ),
          );
          await db.addToCollection(work.collectionId!, MediaKind.video, uid);
        }
        await db.replaceVideoMetadataEpisodes(
          season.id,
          <VideoMetadataEpisodesCompanion>[
            for (int e = 1; e <= episodes; e++)
              VideoMetadataEpisodesCompanion.insert(
                seasonId: season.id,
                bookUid: Value<String?>('show-${offset + e}'),
                episodeNumber: e,
                updatedAt: 1,
              ),
          ],
        );
      }
      expect(await managed(_wholeShow), contains('S02E03'));
    });
  });

  test('AI 下载：全部跨源身份一次查齐，不停在第一个有答案的', () async {
    await addJob('anilist', '11', 1);
    await addJob('tmdb', '900', 2);
    expect(
      (await resolveAiAcquisitionPresence(db, reference))!.managedEpisodeKeys,
      <String>{'S01E01', 'S01E02'},
    );
  });

  // 一季一个条目的资料源：条目自己在卡片上不一定是第 1 季，没写季号的发布按它自己那一季。
  for (final (
        String what,
        String provider,
        String title,
        List<(int, String?)> seasons,
        Map<String, int> expected,
      )
      in <(String, String, String, List<(int, String?)>, Map<String, int>)>[
        (
          '卡片上另有第 1 季',
          'mal',
          'Second Arc',
          <(int, String?)>[(1, '10'), (2, '11')],
          <String, int>{'Second Arc - 03': 2, 'Show - 03': 1, 'Show S02E03': 2},
        ),
        (
          '卡片上只有它：季号是照文件名编的，说明不了什么',
          'anilist',
          'Second Arc',
          <(int, String?)>[(2, '11')],
          <String, int>{'Second Arc - 03': 1, 'Show - 03': 1},
        ),
        (
          '卡片上只有它，作品名带着这个季号',
          'anilist',
          'Show 2nd Season',
          <(int, String?)>[(2, '11')],
          <String, int>{'Show 2nd Season - 03': 2, 'Show - 03': 1},
        ),
        (
          '卡片上只有一季，季行没记条目，作品名也没说',
          'anilist',
          'Second Arc',
          <(int, String?)>[(2, null)],
          <String, int>{'Second Arc - 03': 1, 'Show - 03': 1},
        ),
        (
          '卡片上只有一季，季行没记条目，作品名带着它',
          'anilist',
          'Show 2',
          <(int, String?)>[(2, null)],
          <String, int>{'Show 2 - 03': 2, 'Show - 03': 1},
        ),
        (
          '两季都没记条目：作品名带着的那一季',
          'anilist',
          'Show 2',
          <(int, String?)>[(1, null), (2, null)],
          <String, int>{'Show 2 - 03': 2, 'Show - 03': 1},
        ),
        (
          '两季都没记条目，作品名也没说',
          'anilist',
          'Second Arc',
          <(int, String?)>[(1, null), (2, null)],
          <String, int>{'Second Arc - 03': 1},
        ),
        (
          '作品名带着的那一季是别的条目',
          'anilist',
          'Show 2',
          <(int, String?)>[(1, null), (2, '12')],
          <String, int>{'Show 2 - 03': 1},
        ),
        (
          '两季记着同一个条目：作品名带着的那一季',
          'anilist',
          'Show 2',
          <(int, String?)>[(1, '11'), (2, '11')],
          <String, int>{'Show 2 - 03': 2},
        ),
        (
          '整部剧一个 id 的资料源：季行的 id 不是条目',
          'tmdb',
          'Second Arc',
          <(int, String?)>[(1, '10'), (2, '11')],
          <String, int>{'Second Arc - 03': 1},
        ),
      ]) {
    test('作品自己是第几季：$what', () async {
      final int workId = await db.upsertVideoMetadataWork(
        VideoMetadataWorksCompanion.insert(
          collectionId: Value<int?>(
            await db.createMediaCollection('c', collectionType: 'playlist'),
          ),
          mediaType: 'tv',
          title: title,
          updatedAt: 1,
        ),
      );
      VideoMetadataProviderIdentitiesCompanion identity(
        String key,
        String id, {
        int? seasonId,
        bool primary = false,
      }) => VideoMetadataProviderIdentitiesCompanion.insert(
        identityKey: key,
        seasonId: Value<int?>(seasonId),
        provider: provider,
        externalId: id,
        isPrimary: Value<bool>(primary),
        updatedAt: 1,
      );
      await db.replaceVideoMetadataProviderIdentities(
        workId: workId,
        identities: <VideoMetadataProviderIdentitiesCompanion>[
          identity('work:$workId', '11', primary: true),
        ],
      );
      await db
          .replaceVideoMetadataSeasons(workId, <VideoMetadataSeasonsCompanion>[
            for (final (int number, _) in seasons)
              VideoMetadataSeasonsCompanion.insert(
                workId: workId,
                seasonNumber: number,
                updatedAt: 1,
              ),
          ]);
      for (final VideoMetadataSeasonRow row in await db.getVideoMetadataSeasons(
        workId,
      )) {
        await db.replaceVideoMetadataProviderIdentities(
          seasonId: row.id,
          identities: <VideoMetadataProviderIdentitiesCompanion>[
            for (final (int number, String? id) in seasons)
              if (number == row.seasonNumber && id != null)
                identity('season:${row.id}', id, seasonId: row.id),
          ],
        );
      }
      final VideoLibraryPresence presence = await resolveVideoLibraryPresence(
        db,
        metadataProvider: provider,
        externalId: '11',
        mediaKind: VideoMetadataMediaKind.tv,
      );
      expect(<String, int>{
        for (final String name in expected.keys)
          name: presence.releaseSeasons.seasonOf(
            parseVideoFilename('[Sub] $name.mkv'),
          ),
      }, expected);
    });
  }
}
