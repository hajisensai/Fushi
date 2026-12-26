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

/// 同一部作品在别的资料源身份下下过的集也算已有（BUG-6822 复核）。
void main() {
  late FushiDatabase db;
  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> addJob(String provider, String externalId, int episode) async {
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
        backendKind: 'embedded',
        fingerprint: 'fp',
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    await db.upsertVideoDownloadJobFile(
      VideoDownloadJobFilesCompanion.insert(
        jobId: id,
        originalRelativePath: '[Sub] Show - 0$episode.mkv',
        currentRelativePath: '[Sub] Show - 0$episode.mkv',
        season: const Value<int?>(1),
        episode: Value<int?>(episode),
        createdAt: 1,
        updatedAt: 1,
      ),
    );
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

  test('已经入库：作品的全部身份下的任务都算', () async {
    await addJob('mal', '22', 1);
    await addJob('tmdb', '900', 2);
    final int collectionId = await db.createMediaCollection(
      'Show',
      collectionType: 'playlist',
    );
    final int workId = await db.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        collectionId: Value<int?>(collectionId),
        mediaType: 'tv',
        title: 'Show',
        updatedAt: 1,
      ),
    );
    await db.replaceVideoMetadataProviderIdentities(
      workId: workId,
      identities: <VideoMetadataProviderIdentitiesCompanion>[
        for (final (String provider, String id) in <(String, String)>[
          ('anilist', '11'),
          ('tmdb', '900'),
        ])
          VideoMetadataProviderIdentitiesCompanion.insert(
            identityKey: 'work:$workId:$provider',
            provider: provider,
            externalId: id,
            updatedAt: 1,
          ),
      ],
    );
    expect(await managed(reference), <String>{'S01E01', 'S01E02'});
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
