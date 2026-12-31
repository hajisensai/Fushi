import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/subtitle/library_video_subtitle_backfill.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_source_season.dart';
import 'package:test/test.dart';

/// 播放页搜字幕读的两样库内事实：目录季号与刮削绑定，各读各的。
void main() {
  const String folder = 'D:/Videos/Show';
  const String path = '$folder/Show 5 - 01.mkv';

  Future<FushiDatabase> seed() async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'v',
        title: 'Show 5 - 01',
        videoPath: rootRegistry.toStored(path),
      ),
    );
    final int workId = await db.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        bookUid: const Value<String?>('v'),
        mediaType: 'tv',
        title: 'Show',
        updatedAt: 1,
      ),
    );
    final int seasonId = await db.upsertVideoMetadataSeason(
      VideoMetadataSeasonsCompanion.insert(
        workId: workId,
        seasonNumber: 5,
        updatedAt: 1,
      ),
    );
    await db.upsertVideoMetadataEpisode(
      VideoMetadataEpisodesCompanion.insert(
        seasonId: seasonId,
        episodeNumber: 1,
        bookUid: const Value<String?>('v'),
        updatedAt: 1,
      ),
    );
    return db;
  }

  Future<void> assign(FushiDatabase db, int season) => assignDirectorySeason(
    db,
    directory: rootRegistry.toStored(folder),
    seasonNumber: season,
  );

  test('两样都读得到', () async {
    final FushiDatabase db = await seed();
    final List<Exception> failures = <Exception>[];
    expect(
      await librarySubtitleSeasonFacts(db, 'v', onReadFailed: failures.add),
      (directorySeason: null, bound: (5, 1)),
    );
    await assign(db, 5);
    expect(
      await librarySubtitleSeasonFacts(db, 'v', onReadFailed: failures.add),
      (directorySeason: 5, bound: (5, 1)),
    );
    expect(failures, isEmpty);
  });

  test('绑定读不到：用户指定的目录季号照用', () async {
    final FushiDatabase db = await seed();
    await assign(db, 3);
    await db.customStatement('DROP TABLE video_metadata_episodes');
    final List<Exception> failures = <Exception>[];
    final LibrarySubtitleSeasonFacts facts = await librarySubtitleSeasonFacts(
      db,
      'v',
      onReadFailed: failures.add,
    );
    expect(facts, (directorySeason: 3, bound: null));
    expect(failures, hasLength(1));
    expect(
      videoSubtitleTerms(
        path,
        directorySeason: facts.directorySeason,
        bound: facts.bound,
      ),
      (series: 'Show 5', season: 3),
    );
  });
}
