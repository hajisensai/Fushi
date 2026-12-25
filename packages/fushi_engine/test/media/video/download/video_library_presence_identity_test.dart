import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/acquisition/host_video_acquisition_assembly.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_identity.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/download/video_library_presence.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:test/test.dart';

/// 同一部作品在别的资料源身份下下过的集也算已有（BUG-6452 复核）。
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
}
