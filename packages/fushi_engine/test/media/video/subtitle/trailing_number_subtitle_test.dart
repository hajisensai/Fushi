import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/download/download_confirmed_identity.dart';
import 'package:fushi_engine/media/video/subtitle/library_video_subtitle_backfill.dart';
import 'package:test/test.dart';

/// BUG-6452：库里的视频文件名末尾带裸数字（`Babylon 5 - 01`），补字幕按第几季找。
void main() {
  late FushiDatabase db;

  setUp(() => db = FushiDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<int?> seasonFor(String path, {(int, int)? bound}) async {
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'book',
        title: path,
        videoPath: rootRegistry.toStored(path),
      ),
    );
    final int collectionId = await db.createMediaCollection(
      'c',
      collectionType: 'playlist',
    );
    await db.addToCollection(collectionId, MediaKind.video, 'book');
    final int workId = await db.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        collectionId: Value<int?>(collectionId),
        mediaType: 'tv',
        title: 'Babylon 5',
        updatedAt: 0,
      ),
    );
    await db.replaceVideoMetadataProviderIdentities(
      workId: workId,
      identities: <VideoMetadataProviderIdentitiesCompanion>[
        VideoMetadataProviderIdentitiesCompanion.insert(
          identityKey: 'work:$workId:anilist',
          provider: 'anilist',
          externalId: '1',
          isPrimary: const Value<bool>(true),
          updatedAt: 0,
        ),
      ],
    );
    if (bound case (final int season, final int episode)) {
      await db
          .replaceVideoMetadataSeasons(workId, <VideoMetadataSeasonsCompanion>[
            VideoMetadataSeasonsCompanion.insert(
              workId: workId,
              seasonNumber: season,
              updatedAt: 0,
            ),
          ]);
      await db.replaceVideoMetadataEpisodes(
        (await db.getVideoMetadataSeasons(workId)).single.id,
        <VideoMetadataEpisodesCompanion>[
          VideoMetadataEpisodesCompanion.insert(
            seasonId: (await db.getVideoMetadataSeasons(workId)).single.id,
            bookUid: const Value<String?>('book'),
            episodeNumber: episode,
            updatedAt: 0,
          ),
        ],
      );
    }
    final built = await libraryVideoSubtitleTarget(
      db,
      (await db.getVideoBookByBookUid('book'))!,
      confirmedIdentities: DownloadConfirmedIdentityResolver(db),
    );
    expect(built.target!.media.episode, 1);
    return built.target!.media.season;
  }

  test('没绑过：季号留空，不当第 1 季', () async {
    expect(await seasonFor('/v/[Sub] Babylon 5 - 01.mkv'), isNull);
  });

  test('绑过的按绑定', () async {
    expect(await seasonFor('/v/[Sub] Babylon 5 - 01.mkv', bound: (1, 1)), 1);
  });

  test('文件名里没有季号线索的仍按第 1 季', () async {
    expect(await seasonFor('/v/[Sub] Show - 01.mkv'), 1);
  });
}
