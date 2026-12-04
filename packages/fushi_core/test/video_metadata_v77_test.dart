import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:sqlite3/common.dart' show CommonDatabase;
import 'package:sqlite3/sqlite3.dart' as sqlite3;

/// v77 一步建出的全部表（与 database.dart 里 `from < 77` 那一步逐项相同），按 FK 父子
/// 关系倒序，便于删表造 v76 形状的库。
const List<String> _v77Tables = <String>[
  'video_sidecar_artifacts',
  'video_source_scrape_runs',
  'video_source_scrape_settings',
  'video_metadata_extras',
  'video_metadata_images',
  'video_metadata_credits',
  'video_metadata_work_terms',
  'video_metadata_terms',
  'video_metadata_raw_snapshots',
  'video_metadata_provider_identities',
  'video_metadata_characters',
  'video_metadata_people',
  'video_metadata_episodes',
  'video_metadata_seasons',
  'video_metadata_works',
];

FushiDatabase _freshDatabase() => FushiDatabase.forTesting(
  NativeDatabase.memory(
    setup: (CommonDatabase raw) {
      raw.execute('PRAGMA foreign_keys = ON');
    },
  ),
);

Future<int> _insertVideoSource(FushiDatabase db) => db.insertMediaSource(
  MediaSourcesCompanion.insert(
    label: 'Videos',
    mediaKind: 'video',
    rootPath: r'D:\Videos',
    createdAt: 1,
  ),
);

Future<void> _insertVideo(FushiDatabase db, String bookUid, {int? sourceId}) =>
    db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: bookUid,
        title: bookUid,
        videoPath: StoredPath.external('D:/Videos/$bookUid.mkv'),
        sourceId: Value<int?>(sourceId),
      ),
    );

void main() {
  group('schema v77 video metadata', () {
    late FushiDatabase db;

    setUp(() {
      db = _freshDatabase();
    });

    tearDown(() => db.close());

    test(
      'work owner constraint and stable season/episode replacement',
      () async {
        final int sourceId = await _insertVideoSource(db);
        final int collectionId = await db.createMediaCollection(
          'Series',
          collectionType: 'playlist',
        );
        await _insertVideo(db, 'movie', sourceId: sourceId);
        await _insertVideo(db, 'episode-01', sourceId: sourceId);

        final int tvWorkId = await db.upsertVideoMetadataWork(
          VideoMetadataWorksCompanion.insert(
            collectionId: Value<int?>(collectionId),
            mediaType: 'tv',
            title: 'Series',
            updatedAt: 10,
          ),
        );
        final int movieWorkId = await db.upsertVideoMetadataWork(
          VideoMetadataWorksCompanion.insert(
            bookUid: const Value<String?>('movie'),
            mediaType: 'movie',
            title: 'Movie',
            updatedAt: 10,
          ),
        );
        expect(
          (await db.getVideoMetadataWorkByCollection(collectionId))!.id,
          tvWorkId,
        );
        expect((await db.getVideoMetadataWorkByBook('movie'))!.id, movieWorkId);
        final int sameTvWorkId = await db.upsertVideoMetadataWork(
          VideoMetadataWorksCompanion.insert(
            collectionId: Value<int?>(collectionId),
            mediaType: 'tv',
            title: 'Series renamed by provider',
            updatedAt: 11,
          ),
        );
        expect(sameTvWorkId, tvWorkId);
        expect(
          (await db.getVideoMetadataWorkByCollection(collectionId))!.title,
          'Series renamed by provider',
        );

        await expectLater(
          db
              .into(db.videoMetadataWorks)
              .insert(
                VideoMetadataWorksCompanion.insert(
                  mediaType: 'movie',
                  title: 'No owner',
                  updatedAt: 10,
                ),
              ),
          throwsA(anything),
        );
        await expectLater(
          db
              .into(db.videoMetadataWorks)
              .insert(
                VideoMetadataWorksCompanion.insert(
                  collectionId: Value<int?>(collectionId),
                  bookUid: const Value<String?>('movie'),
                  mediaType: 'movie',
                  title: 'Two owners',
                  updatedAt: 10,
                ),
              ),
          throwsA(anything),
        );

        await db.replaceVideoMetadataSeasons(
          tvWorkId,
          <VideoMetadataSeasonsCompanion>[
            VideoMetadataSeasonsCompanion.insert(
              workId: tvWorkId,
              seasonNumber: 1,
              title: const Value<String?>('Season 1'),
              updatedAt: 10,
            ),
          ],
        );
        final int seasonId = (await db.getVideoMetadataSeasons(
          tvWorkId,
        )).single.id;
        await db.replaceVideoMetadataSeasons(
          tvWorkId,
          <VideoMetadataSeasonsCompanion>[
            VideoMetadataSeasonsCompanion.insert(
              workId: -1,
              seasonNumber: 1,
              title: const Value<String?>('Season One'),
              updatedAt: 11,
            ),
            VideoMetadataSeasonsCompanion.insert(
              workId: -1,
              seasonNumber: 2,
              updatedAt: 11,
            ),
          ],
        );
        final List<VideoMetadataSeasonRow> seasons = await db
            .getVideoMetadataSeasons(tvWorkId);
        expect(
          seasons.map((VideoMetadataSeasonRow row) => row.seasonNumber),
          <int>[1, 2],
        );
        expect(
          seasons.first.id,
          seasonId,
          reason: 'same season keeps its row id',
        );

        await db.replaceVideoMetadataEpisodes(
          seasonId,
          <VideoMetadataEpisodesCompanion>[
            VideoMetadataEpisodesCompanion.insert(
              seasonId: seasonId,
              bookUid: const Value<String?>('episode-01'),
              episodeNumber: 1,
              title: const Value<String?>('Episode 1'),
              updatedAt: 12,
            ),
          ],
        );
        final int episodeId = (await db.getVideoMetadataEpisodes(
          seasonId,
        )).single.id;
        await db.replaceVideoMetadataEpisodes(
          seasonId,
          <VideoMetadataEpisodesCompanion>[
            VideoMetadataEpisodesCompanion.insert(
              seasonId: -1,
              bookUid: const Value<String?>('episode-01'),
              episodeNumber: 1,
              title: const Value<String?>('Episode One'),
              updatedAt: 13,
            ),
          ],
        );
        expect(
          (await db.getVideoMetadataEpisodes(seasonId)).single.id,
          episodeId,
          reason: 'same episode keeps its row id',
        );

        await db.deleteVideoBook('episode-01');
        expect(
          (await db.getVideoMetadataEpisodes(seasonId)).single.bookUid,
          isNull,
          reason: 'deleting a local file only unbinds the provider episode',
        );
      },
    );

    test(
      'provider graph, terms, people, credits and images replace by owner',
      () async {
        final int collectionId = await db.createMediaCollection('Anime');
        final int workId = await db.upsertVideoMetadataWork(
          VideoMetadataWorksCompanion.insert(
            collectionId: Value<int?>(collectionId),
            mediaType: 'tv',
            title: 'Anime',
            updatedAt: 20,
          ),
        );

        await db.replaceVideoMetadataProviderIdentities(
          workId: workId,
          identities: <VideoMetadataProviderIdentitiesCompanion>[
            VideoMetadataProviderIdentitiesCompanion.insert(
              identityKey: 'work:$workId:tmdb',
              provider: 'tmdb',
              externalId: '100',
              isPrimary: const Value<bool>(true),
              updatedAt: 20,
            ),
            VideoMetadataProviderIdentitiesCompanion.insert(
              identityKey: 'work:$workId:imdb',
              provider: 'imdb',
              externalId: 'tt100',
              updatedAt: 20,
            ),
          ],
        );
        await db.replaceVideoMetadataRawSnapshots(
          'work:$workId:tmdb',
          <VideoMetadataRawSnapshotsCompanion>[
            VideoMetadataRawSnapshotsCompanion.insert(
              identityKey: 'ignored-by-dao',
              snapshotKind: 'details',
              rawJson: '{"id":100}',
              fetchedAt: 20,
            ),
          ],
        );
        expect(
          await db.getVideoMetadataProviderIdentities(workId: workId),
          hasLength(2),
        );
        expect(
          (await db.getVideoMetadataRawSnapshots(
            'work:$workId:tmdb',
          )).single.rawJson,
          '{"id":100}',
        );

        await db.replaceVideoMetadataTermsForWork(
          workId: workId,
          terms: <VideoMetadataTermsCompanion>[
            VideoMetadataTermsCompanion.insert(
              termKey: 'genre:animation',
              kind: 'genre',
              name: 'Animation',
              normalizedName: 'animation',
            ),
          ],
          mappings: <VideoMetadataWorkTermsCompanion>[
            VideoMetadataWorkTermsCompanion.insert(
              workId: -1,
              termKey: 'genre:animation',
            ),
          ],
        );
        expect(
          (await db.getVideoMetadataTermsForWork(workId)).single.name,
          'Animation',
        );

        await db.upsertVideoMetadataPeople(<VideoMetadataPeopleCompanion>[
          VideoMetadataPeopleCompanion.insert(
            personKey: 'tmdb:person:7',
            name: 'Voice Actor',
            updatedAt: 20,
          ),
        ]);
        await db
            .upsertVideoMetadataCharacters(<VideoMetadataCharactersCompanion>[
              VideoMetadataCharactersCompanion.insert(
                characterKey: 'bangumi:character:8',
                name: 'Hero',
                updatedAt: 20,
              ),
            ]);
        await db.replaceVideoMetadataCredits(
          workId: workId,
          credits: <VideoMetadataCreditsCompanion>[
            VideoMetadataCreditsCompanion.insert(
              personKey: 'tmdb:person:7',
              characterKey: const Value<String?>('bangumi:character:8'),
              creditKind: 'voice_actor',
              roleName: const Value<String>('Hero'),
              language: const Value<String?>('ja'),
            ),
          ],
        );
        final VideoMetadataCreditRow credit = (await db.getVideoMetadataCredits(
          workId: workId,
        )).single;
        expect(credit.creditKind, 'voice_actor');
        expect(credit.characterKey, 'bangumi:character:8');
        expect(
          (await db.getVideoMetadataPerson('tmdb:person:7'))?.name,
          'Voice Actor',
        );
        expect(
          (await db.getVideoMetadataCharacter('bangumi:character:8'))?.name,
          'Hero',
        );

        await db.replaceVideoMetadataImages(
          workId: workId,
          images: <VideoMetadataImagesCompanion>[
            VideoMetadataImagesCompanion.insert(
              provider: 'fanart',
              kind: 'backdrop',
              remoteUrl: 'https://images.example/backdrop.jpg',
              updatedAt: 20,
            ),
          ],
        );
        expect(
          (await db.getVideoMetadataImages(workId: workId)).single.provider,
          'fanart',
        );
      },
    );

    test(
      'source settings, run and artifact survive/remove with intended FKs',
      () async {
        final int sourceId = await _insertVideoSource(db);
        await _insertVideo(db, 'movie', sourceId: sourceId);
        final int workId = await db.upsertVideoMetadataWork(
          VideoMetadataWorksCompanion.insert(
            bookUid: const Value<String?>('movie'),
            mediaType: 'movie',
            title: 'Movie',
            updatedAt: 30,
          ),
        );

        await db.upsertVideoSourceScrapeSettings(
          VideoSourceScrapeSettingsCompanion.insert(
            sourceId: Value<int>(sourceId),
            providerOverride: const Value<String?>('bangumi'),
            autoAfterScan: const Value<bool>(true),
            updatedAt: 30,
          ),
        );
        final VideoSourceScrapeSettingRow settings = (await db
            .getVideoSourceScrapeSettings(sourceId))!;
        expect(settings.enabled, isTrue);
        expect(settings.providerOverride, 'bangumi');
        expect(settings.nfoPolicy, 'missingOnly');

        final int runId = await db.insertVideoSourceScrapeRun(
          VideoSourceScrapeRunsCompanion.insert(
            sourceId: Value<int?>(sourceId),
            scope: 'source',
            status: 'running',
            startedAt: 30,
            updatedAt: 30,
          ),
        );
        await db.updateVideoSourceScrapeRun(
          runId,
          const VideoSourceScrapeRunsCompanion(
            status: Value<String>('completed'),
            processedWorks: Value<int>(1),
            succeededWorks: Value<int>(1),
            updatedAt: Value<int>(31),
            finishedAt: Value<int?>(31),
          ),
        );
        expect((await db.getVideoSourceScrapeRun(runId))!.status, 'completed');

        final StoredPath path = StoredPath.external(r'D:\Videos\Movie.nfo');
        final int artifactId = await db.upsertVideoSidecarArtifact(
          VideoSidecarArtifactsCompanion.insert(
            sourceId: Value<int?>(sourceId),
            runId: Value<int?>(runId),
            workId: Value<int?>(workId),
            artifactKind: 'nfo',
            path: path,
            sha256: 'old',
            generatorVersion: '1',
            writePolicy: 'missingOnly',
            createdAt: 30,
            updatedAt: 30,
          ),
        );
        final int sameArtifactId = await db.upsertVideoSidecarArtifact(
          VideoSidecarArtifactsCompanion.insert(
            sourceId: Value<int?>(sourceId),
            runId: Value<int?>(runId),
            workId: Value<int?>(workId),
            artifactKind: 'nfo',
            path: path,
            sha256: 'new',
            generatorVersion: '1',
            writePolicy: 'overwrite',
            createdAt: 30,
            updatedAt: 31,
          ),
        );
        expect(sameArtifactId, artifactId);
        expect((await db.getVideoSidecarArtifactByPath(path))!.sha256, 'new');
        expect(
          await db.getVideoSidecarArtifacts(sourceId: sourceId),
          hasLength(1),
        );

        await db.deleteMediaSource(sourceId);
        expect(
          await db.getVideoSourceScrapeSettings(sourceId),
          isNull,
          reason: 'source-owned settings cascade with the source',
        );
        expect(
          (await db.getVideoSourceScrapeRun(runId))!.sourceId,
          isNull,
          reason: 'run audit remains after source removal',
        );
        final VideoSidecarArtifactRow artifact = (await db
            .getVideoSidecarArtifactByPath(path))!;
        expect(artifact.sourceId, isNull);
        expect(
          artifact.sha256,
          'new',
          reason: 'sidecar ownership/hash record must remain',
        );
        expect(
          (await db.getVideoBookByBookUid('movie'))!.sourceId,
          isNull,
          reason: 'existing media remains in the library',
        );
        expect(
          await db.customSelect('PRAGMA foreign_key_check').get(),
          isEmpty,
        );
      },
    );
  });

  test(
    'opening the database interrupts a scrape left running by a hard exit',
    () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'fushi-video-scrape-recovery-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final String databasePath =
          '${temp.path}${Platform.pathSeparator}fushi.db';

      final FushiDatabase first = FushiDatabase.forTestingFile(databasePath);
      final int sourceId = await _insertVideoSource(first);
      final int runId = await first.insertVideoSourceScrapeRun(
        VideoSourceScrapeRunsCompanion.insert(
          sourceId: Value<int?>(sourceId),
          scope: 'source',
          status: 'running',
          startedAt: 100,
          updatedAt: 100,
        ),
      );
      await first.close();

      final FushiDatabase secondary = FushiDatabase.forTestingFile(
        databasePath,
        isMainProcess: false,
      );
      expect(
        (await secondary.getVideoSourceScrapeRun(runId))!.status,
        'running',
        reason: 'a popup/secondary process must not interrupt the main task',
      );
      await secondary.close();

      final FushiDatabase reopened = FushiDatabase.forTestingFile(databasePath);
      addTearDown(reopened.close);
      final VideoSourceScrapeRunRow recovered = (await reopened
          .getVideoSourceScrapeRun(runId))!;

      expect(recovered.status, 'interrupted');
      expect(recovered.phase, 'interrupted');
      expect(recovered.finishedAt, isNotNull);
      expect(recovered.updatedAt, recovered.finishedAt);
    },
  );

  test(
    'v76 -> v77 creates all metadata tables without touching old rows',
    () async {
      // v183 起迁移阶梯只接受真实旧库的形状（v183 段不写存在性守卫），所以夹具不再
      // 手写几张局部表，而是建好全表后把 v77 的产物删掉、版本号写回 76（与
      // migration_v103_manga_download_jobs_test 同一种造法）。
      final Directory temp = await Directory.systemTemp.createTemp(
        'fushi-video-metadata-v76-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final String databasePath =
          '${temp.path}${Platform.pathSeparator}fushi.db';

      final FushiDatabase seed = FushiDatabase.forTestingFile(databasePath);
      await seed.customStatement(
        'INSERT INTO media_sources (id, label, media_kind, root_path, '
        "created_at) VALUES (4, 'Existing source', 'video', 'D:/Videos', 1)",
      );
      await seed.customStatement(
        'INSERT INTO media_collections (id, name, created_at) '
        "VALUES (9, 'Existing collection', 1)",
      );
      await seed.close();

      final sqlite3.Database raw = sqlite3.sqlite3.open(databasePath);
      raw.execute('PRAGMA foreign_keys = OFF');
      for (final String table in _v77Tables) {
        raw.execute('DROP TABLE "$table"');
      }
      raw.execute('PRAGMA user_version = 76');
      raw.close();

      final FushiDatabase db = FushiDatabase.forTestingFile(databasePath);
      addTearDown(db.close);

      final int version =
          (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
            'user_version',
          );
      expect(version, db.schemaVersion);
      expect(db.schemaVersion, greaterThanOrEqualTo(77));
      for (final String table in _v77Tables) {
        expect(
          await db
              .customSelect(
                "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
                variables: <Variable<Object>>[Variable<String>(table)],
              )
              .get(),
          hasLength(1),
          reason: '$table is recreated by the v77 step',
        );
      }

      final int workId = await db.upsertVideoMetadataWork(
        VideoMetadataWorksCompanion.insert(
          collectionId: const Value<int?>(9),
          mediaType: 'tv',
          title: 'Existing collection',
          updatedAt: 40,
        ),
      );
      expect(workId, greaterThan(0));
      await db.upsertVideoSourceScrapeSettings(
        VideoSourceScrapeSettingsCompanion.insert(
          sourceId: const Value<int>(4),
          updatedAt: 40,
        ),
      );
      expect(await db.getVideoSourceScrapeSettings(4), isNotNull);

      final List<Map<String, Object?>> rows = await db
          .customSelect('SELECT name FROM media_collections WHERE id = 9')
          .get()
          .then(
            (List<QueryRow> result) => <Map<String, Object?>>[
              for (final QueryRow row in result) row.data,
            ],
          );
      expect(rows.single['name'], 'Existing collection');
      expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
    },
  );

  test('v77 keeps local extras while online extras are reconciled', () async {
    final FushiDatabase db = _freshDatabase();
    addTearDown(db.close);
    await _insertVideo(db, 'movie');
    await _insertVideo(db, 'local-trailer');
    final int workId = await db.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        bookUid: const Value<String?>('movie'),
        mediaType: 'movie',
        title: 'Movie',
        updatedAt: 70,
      ),
    );
    await db.upsertVideoMetadataExtra(
      VideoMetadataExtrasCompanion.insert(
        extraKey: 'local:local-trailer',
        workId: workId,
        bookUid: const Value<String?>('local-trailer'),
        kind: 'trailer',
        sourceKind: 'local',
        title: 'Local trailer',
        updatedAt: 70,
      ),
    );
    await db.replaceOnlineVideoMetadataExtras(
      workId,
      <VideoMetadataExtrasCompanion>[
        VideoMetadataExtrasCompanion.insert(
          extraKey: 'tmdb:abc',
          workId: workId,
          kind: 'trailer',
          sourceKind: 'online',
          title: 'Official trailer',
          provider: const Value<String?>('tmdb'),
          providerVideoId: const Value<String?>('abc'),
          remoteUrl: const Value<String?>('https://youtu.be/abc'),
          updatedAt: 70,
        ),
      ],
    );
    await db.replaceOnlineVideoMetadataExtras(
      workId,
      <VideoMetadataExtrasCompanion>[
        VideoMetadataExtrasCompanion.insert(
          extraKey: 'tmdb:def',
          workId: workId,
          kind: 'featurette',
          sourceKind: 'online',
          title: 'Featurette',
          remoteUrl: const Value<String?>('https://youtu.be/def'),
          updatedAt: 71,
        ),
      ],
    );

    final List<VideoMetadataExtraRow> extras = await db.getVideoMetadataExtras(
      workId,
    );
    expect(
      extras.map((VideoMetadataExtraRow row) => row.extraKey),
      containsAll(<String>['local:local-trailer', 'tmdb:def']),
    );
    expect(
      extras.map((VideoMetadataExtraRow row) => row.extraKey),
      isNot(contains('tmdb:abc')),
    );
    expect(
      db.schemaVersion,
      greaterThanOrEqualTo(77),
      reason: 'v77 = video metadata extras used by this test',
    );
  });

  group('BUG-2754 video delete with local extras', () {
    Future<int> seedWork(FushiDatabase db, String ownerUid) =>
        db.upsertVideoMetadataWork(
          VideoMetadataWorksCompanion.insert(
            bookUid: Value<String?>(ownerUid),
            mediaType: 'movie',
            title: ownerUid,
            updatedAt: 1,
          ),
        );

    Future<void> seedLocalExtra(
      FushiDatabase db,
      int workId,
      String extraUid,
    ) => db.upsertVideoMetadataExtra(
      VideoMetadataExtrasCompanion.insert(
        extraKey: 'local:$extraUid',
        workId: workId,
        bookUid: Value<String?>(extraUid),
        kind: 'featurette',
        sourceKind: 'local',
        title: extraUid,
        updatedAt: 1,
      ),
    );

    Future<void> seedOnlineExtra(FushiDatabase db, int workId) =>
        db.replaceOnlineVideoMetadataExtras(
          workId,
          <VideoMetadataExtrasCompanion>[
            VideoMetadataExtrasCompanion.insert(
              extraKey: 'tmdb:online',
              workId: workId,
              kind: 'trailer',
              sourceKind: 'online',
              title: 'Online trailer',
              remoteUrl: const Value<String?>('https://youtu.be/online'),
              updatedAt: 1,
            ),
          ],
        );

    test('deleting a video mounted as a local extra succeeds', () async {
      final FushiDatabase db = _freshDatabase();
      addTearDown(db.close);
      await _insertVideo(db, 'movie');
      await _insertVideo(db, 'extra');
      final int workId = await seedWork(db, 'movie');
      await seedLocalExtra(db, workId, 'extra');
      await seedOnlineExtra(db, workId);

      // 修复前：FK SET NULL 撞 CHECK(local ⇒ book_uid NOT NULL)，整个事务回滚。
      await db.deleteVideoBook('extra');

      expect(await db.getVideoBookByBookUid('extra'), isNull);
      final List<VideoMetadataExtraRow> extras = await db
          .getVideoMetadataExtras(workId);
      expect(extras.map((VideoMetadataExtraRow row) => row.extraKey), <String>[
        'tmdb:online',
      ], reason: 'local extra row leaves with its video; online extra stays');
      expect(await db.getVideoBookByBookUid('movie'), isNotNull);
      expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
    });

    test('deleteVideoBooks clears every owned table in one batch', () async {
      final FushiDatabase db = _freshDatabase();
      addTearDown(db.close);
      const List<String> doomed = <String>['a', 'b', 'c'];
      for (final String uid in <String>[...doomed, 'keep']) {
        await _insertVideo(db, uid);
        await db.replaceCuesForBook(uid, <AudioCuesCompanion>[
          AudioCuesCompanion.insert(
            bookKey: uid,
            chapterHref: 'video://default',
            sentenceIndex: 0,
            textFragmentId: '',
            cueText: uid,
            startMs: 0,
            endMs: 1,
            audioFileIndex: 0,
          ),
        ]);
        await db.upsertShelfOrder(MediaKind.video, uid, 1);
        await db.upsertVideoFileSpec(
          VideoFileSpecsCompanion.insert(
            filePath: StoredPath.external('D:/Videos/$uid.mkv'),
            fileSizeBytes: 1,
            fileModifiedAt: 1,
            probedAt: 1,
            probeVersion: 1,
          ),
        );
      }
      final int tagId = await db.createTag('Tag', 0xFF000000);
      for (final String uid in <String>[...doomed, 'keep']) {
        await db.addTagToVideoBook(uid, tagId);
      }
      final int workId = await seedWork(db, 'keep');
      await seedLocalExtra(db, workId, 'b');
      final int emptied = await db.createMediaCollection('Only doomed');
      final int kept = await db.createMediaCollection('Mixed');
      await db.addToCollection(emptied, MediaKind.video, 'a');
      await db.addToCollection(emptied, MediaKind.video, 'c');
      await db.addToCollection(kept, MediaKind.video, 'b');
      await db.addToCollection(kept, MediaKind.video, 'keep');

      final List<VideoBookRow> deleted = await db.deleteVideoBooks(<String>[
        ...doomed,
        'missing',
      ]);

      expect(
        deleted.map((VideoBookRow row) => row.bookUid).toSet(),
        doomed.toSet(),
        reason: 'returns pre-delete snapshots of rows that existed',
      );
      for (final String uid in doomed) {
        expect(await db.getVideoBookByBookUid(uid), isNull);
        expect(await db.getCuesForBook(uid), isEmpty);
        expect(await db.getShelfEntry(MediaKind.video, uid), isNull);
        expect(
          await db.videoFileSpec(StoredPath.external('D:/Videos/$uid.mkv')),
          isNull,
        );
      }
      expect(await db.getVideoMetadataExtras(workId), isEmpty);
      final List<TagAssignmentRow> tags = await db.getAllTagAssignments();
      expect(tags.map((TagAssignmentRow row) => row.entryKey), <String>[
        'keep',
      ]);
      final List<MediaCollectionRow> collections = await db
          .getAllMediaCollections();
      expect(collections.map((MediaCollectionRow row) => row.id), <int>[
        kept,
      ], reason: 'collection emptied by the batch is removed');
      expect(
        (await db.getCollectionItems(
          kept,
        )).map((MediaCollectionItemRow row) => row.entryKey),
        <String>['keep'],
      );
      // 幸存者一行不少。
      expect(await db.getVideoBookByBookUid('keep'), isNotNull);
      expect(await db.getCuesForBook('keep'), hasLength(1));
      expect(await db.getShelfEntry(MediaKind.video, 'keep'), isNotNull);
      expect(
        await db.videoFileSpec(StoredPath.external('D:/Videos/keep.mkv')),
        isNotNull,
      );
      expect(await db.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
    });

    test('播放列表里有读不出的集也删得掉：好集的规格缓存照常清，坏集不进清单', () async {
      final FushiDatabase db = _freshDatabase();
      addTearDown(db.close);
      await db
          .into(db.videoBooks)
          .insert(
            VideoBooksCompanion.insert(
              bookUid: 'pl',
              title: 'pl',
              videoPath: StoredPath.external('D:/Videos/main.mkv'),
            ),
          );
      // 第 2 集的路径是空串、第 3 集不是对象：读成 UnreadablePathElement（坏一集不坏整列）。
      await db.customStatement(
        'UPDATE video_books SET playlist_json = ? WHERE book_uid = ?',
        <Object?>[
          '[{"title":"1","path":"fushi-ext:D:/Videos/a.mkv"},'
              '{"title":"2","path":""},"junk"]',
          'pl',
        ],
      );
      for (final String name in <String>['main', 'a', 'other']) {
        await db.upsertVideoFileSpec(
          VideoFileSpecsCompanion.insert(
            filePath: StoredPath.external('D:/Videos/$name.mkv'),
            fileSizeBytes: 1,
            fileModifiedAt: 1,
            probedAt: 1,
            probeVersion: 1,
          ),
        );
      }
      final VideoBookRow row = (await db.getVideoBookByBookUid('pl'))!;
      expect(row.playlistJson, hasLength(3));
      expect(videoBookFilePaths(row), <StoredPath>[
        StoredPath.external('D:/Videos/main.mkv'),
        StoredPath.external('D:/Videos/a.mkv'),
      ], reason: '读不出的集不指向任何文件，类型上就进不了按值删除的清单');

      final List<VideoBookRow> deleted = await db.deleteVideoBooks(<String>[
        'pl',
      ]);

      expect(deleted.map((VideoBookRow r) => r.bookUid), <String>['pl']);
      expect(await db.getVideoBookByBookUid('pl'), isNull);
      for (final String name in <String>['main', 'a']) {
        expect(
          await db.videoFileSpec(StoredPath.external('D:/Videos/$name.mkv')),
          isNull,
          reason: name,
        );
      }
      expect(
        await db.videoFileSpec(StoredPath.external('D:/Videos/other.mkv')),
        isNotNull,
      );
    });

    test('deleteVideoBooks chunks past the SQLite variable limit', () async {
      final FushiDatabase db = _freshDatabase();
      addTearDown(db.close);
      final List<String> uids = <String>[for (int i = 0; i < 1100; i++) 'v$i'];
      await db.batch((Batch batch) {
        for (final String uid in uids) {
          batch.insert(
            db.videoBooks,
            VideoBooksCompanion.insert(
              bookUid: uid,
              title: uid,
              videoPath: StoredPath.external('D:/Videos/$uid.mkv'),
            ),
          );
        }
      });
      final List<VideoBookRow> deleted = await db.deleteVideoBooks(uids);
      expect(deleted, hasLength(1100));
      expect(await db.allVideoBooks(), isEmpty);
    });
  });

  group('resolveVideoMetadataWorkForCollection', () {
    late FushiDatabase db;
    setUp(() => db = _freshDatabase());
    tearDown(() => db.close());

    Future<int> bookWork(String bookUid) => db.upsertVideoMetadataWork(
      VideoMetadataWorksCompanion.insert(
        bookUid: Value<String?>(bookUid),
        mediaType: 'tv',
        title: bookUid,
        updatedAt: 1,
      ),
    );

    test('合集自己的作品行优先', () async {
      final int collectionId = await db.createMediaCollection('Series');
      await _insertVideo(db, 'ep1');
      await db.addToCollectionRaw(collectionId, 'video', 'ep1');
      await bookWork('ep1');
      final int own = await db.upsertVideoMetadataWork(
        VideoMetadataWorksCompanion.insert(
          collectionId: Value<int?>(collectionId),
          mediaType: 'tv',
          title: 'Series',
          updatedAt: 1,
        ),
      );
      expect(
        (await db.resolveVideoMetadataWorkForCollection(collectionId))!.id,
        own,
      );
    });

    test('只下了第一集（资料挂在单集上）→ 合集页照样拿到这部作品', () async {
      final int collectionId = await db.createMediaCollection('Kurumi');
      await _insertVideo(db, 'ep1');
      await db.addToCollectionRaw(collectionId, 'video', 'ep1');
      final int work = await bookWork('ep1');
      expect(await db.getVideoMetadataWorkByCollection(collectionId), isNull);
      expect(
        (await db.resolveVideoMetadataWorkForCollection(collectionId))!.id,
        work,
      );
    });

    test('多个成员各自一部作品（播放列表）→ 不猜', () async {
      final int collectionId = await db.createMediaCollection('Mixed');
      for (final String uid in <String>['a', 'b']) {
        await _insertVideo(db, uid);
        await db.addToCollectionRaw(collectionId, 'video', uid);
        await bookWork(uid);
      }
      expect(
        await db.resolveVideoMetadataWorkForCollection(collectionId),
        isNull,
      );
    });

    test('别的合集的成员不算', () async {
      final int mine = await db.createMediaCollection('Mine');
      final int other = await db.createMediaCollection('Other');
      await _insertVideo(db, 'x');
      await db.addToCollectionRaw(other, 'video', 'x');
      await bookWork('x');
      expect(await db.resolveVideoMetadataWorkForCollection(mine), isNull);
    });
  });
}
