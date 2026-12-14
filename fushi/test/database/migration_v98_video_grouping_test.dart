import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:test/test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

import '../../../packages/fushi_core/test/support/legacy_ladder_fixture.dart';

void main() {
  test(
    'v97 upgrade preserves sources and manual collections with series default',
    () async {
      final Directory directory = Directory.systemTemp.createTempSync(
        'video_grouping_v98',
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final String path = '${directory.path}/test.db';
      final FushiDatabase original = createV182Database(path);
      await original
          .into(original.mediaSources)
          .insert(
            MediaSourcesCompanion.insert(
              label: 'Difficulty',
              mediaKind: 'video',
              rootPath: 'D:/lessons',
              createdAt: 123,
            ),
          );
      await original
          .into(original.mediaCollections)
          .insert(
            MediaCollectionsCompanion.insert(
              name: 'My lessons',
              createdAt: 456,
            ),
          );
      await original.customStatement(
        'INSERT INTO video_books (book_uid, title, video_path) '
        "VALUES ('lesson', 'Lesson', 'D:/lessons/easy/a.mp4')",
      );
      await original.close();
      forgeLegacyVersion(path, 97, (sqlite3.Database raw) {
        raw.execute('ALTER TABLE video_books DROP COLUMN video_grouping_mode');
        raw.execute(
          'ALTER TABLE media_sources DROP COLUMN video_grouping_mode',
        );
        raw.execute(
          'ALTER TABLE media_collections DROP COLUMN source_folder_path',
        );
      });
      final FushiDatabase step = FushiDatabase.atFile(
        path,
        isMainProcess: false,
        hostContext: ladderTo(98),
      );
      // 先在 v98 核对该台阶的产物，再升至当前版验证 DAO（来源行的 last_scan_id 是 v183 才加的）。
      try {
        expect(
          (await step.customSelect('PRAGMA user_version').getSingle())
              .read<int>('user_version'),
          98,
        );
        expect(
          (await step
                  .customSelect('SELECT video_grouping_mode FROM media_sources')
                  .getSingle())
              .read<String>('video_grouping_mode'),
          'series',
        );
        expect(
          (await step
                  .customSelect('SELECT video_grouping_mode FROM video_books')
                  .getSingle())
              .readNullable<String>('video_grouping_mode'),
          isNull,
        );
        expect(
          (await step
                  .customSelect(
                    'SELECT source_folder_path FROM media_collections',
                  )
                  .getSingle())
              .readNullable<String>('source_folder_path'),
          isNull,
        );
      } finally {
        await step.close();
      }
      final FushiDatabase upgraded = FushiDatabase.atFile(
        path,
        isMainProcess: false,
      );
      addTearDown(upgraded.close);
      expect(
        (await upgraded.select(upgraded.videoBooks).getSingle()).title,
        'Lesson',
      );
      expect(
        (await upgraded.select(upgraded.videoBooks).getSingle())
            .videoGroupingMode,
        isNull,
      );
      await upgraded
          .update(upgraded.videoBooks)
          .write(const VideoBooksCompanion(videoGroupingMode: Value('folder')));
      expect(
        (await upgraded.select(upgraded.videoBooks).getSingle())
            .videoGroupingMode,
        'folder',
      );
      final MediaSourceRow source = await upgraded
          .select(upgraded.mediaSources)
          .getSingle();
      expect(source.label, 'Difficulty');
      expect(source.rootPath, 'D:/lessons');
      expect(source.createdAt, 123);
      expect(source.videoGroupingMode, 'series');
      expect(source.configJson, isNull);
      final MediaCollectionRow collection = await upgraded
          .select(upgraded.mediaCollections)
          .getSingle();
      expect(collection.name, 'My lessons');
      expect(collection.createdAt, 456);
      expect(collection.sourceFolderPath, isNull);
      expect(
        (await upgraded.customSelect('PRAGMA user_version').getSingle())
            .read<int>('user_version'),
        upgraded.schemaVersion,
      );

      await upgraded
          .update(upgraded.mediaSources)
          .write(
            const MediaSourcesCompanion(videoGroupingMode: Value('folder')),
          );
      await upgraded
          .update(upgraded.mediaCollections)
          .write(
            MediaCollectionsCompanion(
              sourceFolderPath: Value(rootRegistry.toStored('D:/lessons/easy')),
            ),
          );
      final MediaSourceRow updated = await upgraded
          .select(upgraded.mediaSources)
          .getSingle();
      expect(updated.videoGroupingMode, 'folder');
      expect(updated.copyWith(label: 'Renamed').videoGroupingMode, 'folder');
      expect(
        MediaSourceRow.fromJson(updated.toJson()).videoGroupingMode,
        'folder',
      );
      expect(updated.configJson, isNull);
      expect(
        (await upgraded.select(upgraded.mediaCollections).getSingle())
            .sourceFolderPath,
        rootRegistry.toStored('D:/lessons/easy'),
      );
    },
  );
}
