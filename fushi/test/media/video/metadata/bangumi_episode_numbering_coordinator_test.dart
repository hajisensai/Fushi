import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/bangumi_video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Bangumi 续作条目：ep = 1..12，sort = 26..37（同 進撃の巨人 Season 2 的形状）。
/// 端到端看本地文件绑到哪一集：季内编号与总集号两种命名都要落在条目内第 1 / 2 集。
void main() {
  late FushiDatabase db;
  late Directory directory;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    directory = await Directory.systemTemp.createTemp('bgm-numbering-');
  });
  tearDown(() async {
    await db.close();
    await directory.delete(recursive: true);
  });

  Future<Map<String, (int, int, String?)>> scrape(List<String> files) async {
    const String title = 'Titan Sequel';
    final int sourceId = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Source',
        mediaKind: 'video',
        rootPath: directory.path,
        createdAt: 1,
      ),
    );
    final int collectionId = await db.createMediaCollection(
      title,
      collectionType: 'playlist',
    );
    for (final (int index, String name) in files.indexed) {
      final File file = File(p.join(directory.path, name));
      await file.writeAsBytes(<int>[0]);
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value<String>('book-$index'),
          title: const Value<String>(title),
          videoPath: Value<StoredPath?>(rootRegistry.toStored(file.path)),
          sourceId: Value<int?>(sourceId),
        ),
      );
      await db.addToCollection(collectionId, MediaKind.video, 'book-$index');
    }
    await db.upsertVideoSourceScrapeSettings(
      VideoSourceScrapeSettingsCompanion.insert(
        sourceId: Value<int>(sourceId),
        writeNfo: const Value<bool>(false),
        writeImages: const Value<bool>(false),
        updatedAt: 1,
      ),
    );

    final http.Client client = MockClient(_reply);
    addTearDown(client.close);
    final VideoSourceScrapeCoordinator coordinator =
        VideoSourceScrapeCoordinator(
          primaryProvider: VideoMetadataProviderKind.bangumi,
          database: db,
          config: const VideoSourceScrapeGlobalConfig(),
          registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
            BangumiVideoMetadataProvider(client: client),
          ]),
        );
    addTearDown(coordinator.close);
    final SourceScrapeReport report = await coordinator.scrapeSource(
      (await db.getMediaSourceById(sourceId))!,
      cancellationToken: VideoSourceScrapeCancellationToken(),
      onProgress: (_) {},
    );
    expect(report.succeededWorks, 1, reason: '${report.errors}');

    final VideoMetadataWorkRow work = (await db
        .getVideoMetadataWorkByCollection(collectionId))!;
    return <String, (int, int, String?)>{
      for (final VideoMetadataSeasonRow season
          in await db.getVideoMetadataSeasons(work.id))
        for (final VideoMetadataEpisodeRow episode
            in await db.getVideoMetadataEpisodes(season.id))
          if (episode.bookUid case final String uid)
            uid: (season.seasonNumber, episode.episodeNumber, episode.title),
    };
  }

  test('S02E01 naming binds to the subject\'s first episode', () async {
    expect(
      await scrape(<String>[
        'Titan Sequel S02E01.mkv',
        'Titan Sequel S02E02.mkv',
      ]),
      <String, (int, int, String?)>{
        'book-0': (2, 1, 'Title 26'),
        'book-1': (2, 2, 'Title 27'),
      },
    );
  });

  test('series-wide numbering is translated to in-subject episodes', () async {
    expect(
      await scrape(<String>['Titan Sequel - 26.mkv', 'Titan Sequel - 27.mkv']),
      <String, (int, int, String?)>{
        'book-0': (1, 1, 'Title 26'),
        'book-1': (1, 2, 'Title 27'),
      },
    );
  });
}

Future<http.Response> _reply(http.Request request) async {
  const Map<String, Object?> subject = <String, Object?>{
    'id': 118335,
    'type': 2,
    'name': 'Titan Sequel',
    'platform': 'TV',
    'eps': 12,
  };
  final Map<String, Object?> body = switch (request.url.path) {
    '/v0/search/subjects' => <String, Object?>{
      'data': <Object?>[subject],
    },
    '/v0/subjects/118335' => subject,
    _ => <String, Object?>{
      'total': 12,
      'data': <Object?>[
        for (int i = 1; i <= 12; i++)
          <String, Object?>{
            'subject_id': 118335,
            'type': 0,
            'id': 700 + i,
            'ep': i,
            'sort': i + 25,
            'name': 'Title ${i + 25}',
          },
      ],
    },
  };
  return http.Response.bytes(utf8.encode(jsonEncode(body)), 200);
}
