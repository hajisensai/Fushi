import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/metadata/anime_episode_relations.dart';
import 'package:fushi_engine/media/video/metadata/anime_identity_mapping.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_transport.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

/// 设计稿 B：多季一张卡。一个本地合集含多季（季目录 / 绝对集号）时，用 Fribb
/// 同一 TMDB 剧的季条目序列把各季映射到各自 MAL id 逐季抓分集，绝对集号经
/// anime-relations 重定向；卡片仍是这一个合集。
///
/// 数据形状照 Frieren 真实条目：S1 = MAL 52991 / anidb 17617（28 集），
/// S2 = MAL 59978 / anidb 18886（tmdb 同剧 209867，offset 28）；
/// anime-relations：`52991:29-38 -> 59978:1-10!`。
const String _fribb =
    '['
    '{"anidb_id":17617,"mal_id":52991,"themoviedb_id":{"tv":209867},'
    '"season":{"tvdb":1,"tmdb":1},"type":"TV"},'
    '{"anidb_id":18886,"mal_id":59978,"themoviedb_id":{"tv":209867},'
    '"season":{"tvdb":2,"tmdb":1},"episode_offset":{"tmdb":28},"type":"TV"}'
    ']';
const String _relations =
    '::meta\n- version: 1\n\n::rules\n'
    '- 52991|46474|154587:29-38 -> 59978|49240|182255:1-10!\n';

void main() {
  late FushiDatabase db;
  late Directory directory;
  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    // 目录名里不能带 season 字样：parseVideoPath 会从父目录名回落季号。
    directory = await Directory.systemTemp.createTemp('frieren-lib-');
  });
  tearDown(() async {
    await db.close();
    await directory.delete(recursive: true);
  });

  Future<SourceScrapeReport> scrape(
    _MalProvider mal, {
    required List<String> fileNames,
    bool withRelations = true,
    String fribb = _fribb,
  }) async {
    final SourceLibraryRow source = await _source(db, directory, fileNames);
    final VideoSourceScrapeCoordinator coordinator =
        VideoSourceScrapeCoordinator(
          // 本用例测的是 MAL 主源形态（2026-09-20 起默认主源是 AniDB，MAL 仍可选）。
          primaryProvider: VideoMetadataProviderKind.mal,
          database: db,
          config: const VideoSourceScrapeGlobalConfig(),
          registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[mal]),
          identityMapping: AnimeIdentityMapping(
            httpClient: VideoMetadataHttpClient(
              client: MockClient((_) async => http.Response(fribb, 200)),
            ),
          ),
          episodeRelations: withRelations
              ? AnimeEpisodeRelationsCatalog(
                  httpClient: VideoMetadataHttpClient(
                    client: MockClient(
                      (_) async => http.Response(_relations, 200),
                    ),
                  ),
                )
              : null,
        );
    addTearDown(coordinator.close);
    return coordinator.scrapeSource(
      source,
      cancellationToken: VideoSourceScrapeCancellationToken(),
      onProgress: (_) {},
    );
  }

  Future<Map<(int, int), String?>> boundEpisodes() async {
    final MediaCollectionRow collection = (await db
        .getMediaCollectionByNaturalKey('Frieren', 'playlist'))!;
    final VideoMetadataWorkRow work = (await db
        .getVideoMetadataWorkByCollection(collection.id))!;
    final Map<(int, int), String?> result = <(int, int), String?>{};
    for (final VideoMetadataSeasonRow season
        in await db.getVideoMetadataSeasons(work.id)) {
      for (final VideoMetadataEpisodeRow episode
          in await db.getVideoMetadataEpisodes(season.id)) {
        result[(season.seasonNumber, episode.episodeNumber)] = episode.bookUid;
      }
    }
    return result;
  }

  test('season folders fetch each season from its own MAL entry', () async {
    final _MalProvider mal = _MalProvider();
    final SourceScrapeReport report = await scrape(
      mal,
      fileNames: <String>[
        'Frieren S01E01.mkv',
        'Frieren S02E01.mkv',
        'Frieren S02E02.mkv',
      ],
    );
    expect(report.succeededWorks, 1, reason: '${report.errors}');
    expect(mal.fetchedIds, containsAll(<String>['52991', '59978']));
    final Map<(int, int), String?> bound = await boundEpisodes();
    expect(bound[(1, 1)], 'book-0');
    expect(bound[(2, 1)], 'book-1');
    expect(bound[(2, 2)], 'book-2');
    expect(bound.keys.where(((int, int) key) => key.$1 == 2), hasLength(10));
  });

  test(
    'later cours contribute their own voice cast to the work (BUG-2612)',
    () async {
      final _MalProvider mal = _MalProvider();
      final SourceScrapeReport report = await scrape(
        mal,
        fileNames: <String>['Frieren S01E01.mkv', 'Frieren S02E01.mkv'],
      );
      expect(report.succeededWorks, 1, reason: '${report.errors}');
      final MediaCollectionRow collection = (await db
          .getMediaCollectionByNaturalKey('Frieren', 'playlist'))!;
      final VideoMetadataWorkRow work = (await db
          .getVideoMetadataWorkByCollection(collection.id))!;
      final List<VideoMetadataCreditRow> credits = await db
          .getVideoMetadataCredits(workId: work.id);
      expect(
        credits.map((VideoMetadataCreditRow c) => c.roleName).toList(),
        <String>['Frieren', 'Ubel'],
        reason: '主角不重复，第二季新登场的 Ubel 进作品级人物表',
      );
    },
  );

  test('absolute numbering is redirected through anime-relations', () async {
    final _MalProvider mal = _MalProvider();
    final SourceScrapeReport report = await scrape(
      mal,
      fileNames: <String>[
        '[Sub] Frieren - 01.mkv',
        '[Sub] Frieren - 28.mkv',
        '[Sub] Frieren - 29.mkv',
        '[Sub] Frieren - 30.mkv',
      ],
    );
    expect(report.succeededWorks, 1, reason: '${report.errors}');
    final Map<(int, int), String?> bound = await boundEpisodes();
    expect(bound[(1, 1)], 'book-0');
    expect(bound[(1, 28)], 'book-1');
    expect(bound[(2, 1)], 'book-2', reason: '29 → S2E1（anime-relations）');
    expect(bound[(2, 2)], 'book-3');
    expect(bound[(1, 29)], isNull);
  });

  test('without a relation rule the season episode counts decide', () async {
    final _MalProvider mal = _MalProvider();
    final SourceScrapeReport report = await scrape(
      mal,
      fileNames: <String>['[Sub] Frieren - 01.mkv', '[Sub] Frieren - 30.mkv'],
      withRelations: false,
    );
    expect(report.succeededWorks, 1, reason: '${report.errors}');
    final Map<(int, int), String?> bound = await boundEpisodes();
    expect(bound[(2, 2)], 'book-1', reason: '30 − 28 = S2E2（按季集数累加）');
  });

  test('总集号按播出顺序往下折算：第 2 季后半段在第 3 季之前', () async {
    // 第 1 季 28 集，第 2 季分两段（12 集、偏移 12 的 10 集），第 3 季 16 集。
    String row(int anidb, int mal, int season, [int offset = 0]) =>
        '{"anidb_id":$anidb,"mal_id":$mal,"themoviedb_id":{"tv":209867},'
        '"season":{"tvdb":$season,"tmdb":$season},'
        '"episode_offset":{"tvdb":$offset,"tmdb":$offset},"type":"TV"}';
    final _MalProvider mal = _MalProvider(const <String, (String, int)>{
      '52991': ('Sousou no Frieren', 28),
      '60001': ('Sousou no Frieren 2nd Season', 12),
      '60002': ('Sousou no Frieren 2nd Season Part 2', 10),
      '60003': ('Sousou no Frieren 3rd Season', 16),
    });
    final SourceScrapeReport report = await scrape(
      mal,
      fileNames: <String>[
        '[Sub] Frieren - 01.mkv',
        '[Sub] Frieren - 41.mkv',
        '[Sub] Frieren - 51.mkv',
      ],
      withRelations: false,
      fribb:
          '[${<String>[row(1, 52991, 1), row(2, 60001, 2), row(3, 60002, 2, 12), row(4, 60003, 3)].join(',')}]',
    );
    expect(report.succeededWorks, 1, reason: '${report.errors}');
    final Map<(int, int), String?> bound = await boundEpisodes();
    expect(bound[(3, 1)], 'book-1', reason: '41 − 28 − 12 = 第 2 季后半第 1 集');
    expect(bound[(4, 1)], 'book-2', reason: '51 − 28 − 12 − 10 = 第 3 季第 1 集');
    expect(
      bound.keys.where(((int, int) key) => key.$1 == 3),
      hasLength(10),
      reason: '卡片第 3 季是只有 10 集的后半段，不是 16 集的第 3 季',
    );
  });

  test('an absolute number past every known season stays unverified', () async {
    final _MalProvider mal = _MalProvider();
    final SourceScrapeReport report = await scrape(
      mal,
      fileNames: <String>['[Sub] Frieren - 01.mkv', '[Sub] Frieren - 99.mkv'],
    );
    expect(report.succeededWorks, 1, reason: '${report.errors}');
    final Map<(int, int), String?> bound = await boundEpisodes();
    expect(bound.values, isNot(contains('book-1')));
    expect(
      report.warnings.any(
        (SourceScrapeIssue issue) => issue.message.contains('绝对集号 99'),
      ),
      isTrue,
    );
  });
}

Future<SourceLibraryRow> _source(
  FushiDatabase db,
  Directory root,
  List<String> fileNames,
) async {
  final int sourceId = await db.insertMediaSource(
    MediaSourcesCompanion.insert(
      label: 'Source',
      mediaKind: 'video',
      rootPath: root.path,
      createdAt: 1,
    ),
  );
  final int collectionId = await db.createMediaCollection(
    'Frieren',
    collectionType: 'playlist',
  );
  for (int index = 0; index < fileNames.length; index++) {
    final File file = File(p.join(root.path, fileNames[index]));
    await file.writeAsBytes(<int>[0]);
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value<String>('book-$index'),
        title: const Value<String>('Frieren'),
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
  return (await db.getMediaSourceById(sourceId))!;
}

/// MAL 假源：52991 = 第一季 28 集、59978 = 第二季 10 集；标题搜索只回第一季。
class _MalProvider implements VideoMetadataProvider {
  _MalProvider([
    this._entries = const <String, (String, int)>{
      '52991': ('Sousou no Frieren', 28),
      '59978': ('Sousou no Frieren 2nd Season', 10),
    },
  ]);

  final List<String> fetchedIds = <String>[];
  int searchCalls = 0;

  final Map<String, (String, int)> _entries;

  @override
  VideoMetadataProviderKind get providerKind => VideoMetadataProviderKind.mal;

  @override
  bool get isAvailable => true;

  VideoMetadataWork? _work(String id) {
    final (String, int)? entry = _entries[id];
    if (entry == null) return null;
    return VideoMetadataWork(
      provider: providerKind,
      kind: VideoMetadataMediaKind.tv,
      title: entry.$1,
      aliases: const <String>['Frieren'],
      episodeCount: entry.$2,
      ids: <VideoMetadataId>[
        VideoMetadataId(type: 'mal', value: id, isDefault: true),
      ],
      // 每个 cour 各列自己的声优：主角两季都在，Ubel 只在第二季登场。
      credits: <VideoMetadataCredit>[
        _voice('Tanezaki, Atsumi', 'Frieren', 'p1', photo: id == '52991'),
        if (id == '59978') _voice('Ichinose, Kana', 'Ubel', 'p2'),
      ],
    );
  }

  static VideoMetadataCredit _voice(
    String person,
    String role,
    String personId, {
    bool photo = true,
  }) => VideoMetadataCredit(
    kind: VideoMetadataCreditKind.voiceActor,
    person: VideoMetadataPerson(
      name: person,
      profileUrl: photo ? 'https://img/$personId.jpg' : null,
      ids: <VideoMetadataId>[VideoMetadataId(type: 'mal', value: personId)],
    ),
    character: VideoMetadataCharacter(name: role),
    roleName: role,
    language: 'ja',
  );

  @override
  Future<List<VideoMetadataWork>> search(
    VideoMetadataSearchRequest request,
  ) async {
    searchCalls++;
    return <VideoMetadataWork>[_work('52991')!];
  }

  @override
  Future<VideoMetadataWork?> fetchWork(VideoMetadataLookup lookup) async {
    fetchedIds.add(lookup.externalId);
    return _work(lookup.externalId);
  }

  @override
  Future<List<VideoMetadataSeason>> fetchSeasons(
    VideoMetadataLookup lookup,
  ) async {
    final VideoMetadataWork? work = _work(lookup.externalId);
    if (work == null) return const <VideoMetadataSeason>[];
    return <VideoMetadataSeason>[
      VideoMetadataSeason(
        seasonNumber: 1,
        title: work.title,
        episodeCount: work.episodeCount,
        ids: work.ids,
      ),
    ];
  }

  @override
  Future<List<VideoMetadataEpisode>> fetchEpisodes(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
  }) async {
    final (String, int)? entry = _entries[lookup.externalId];
    if (entry == null || seasonNumber != 1) {
      return const <VideoMetadataEpisode>[];
    }
    return <VideoMetadataEpisode>[
      for (int number = 1; number <= entry.$2; number++)
        VideoMetadataEpisode(
          seasonNumber: 1,
          episodeNumber: number,
          absoluteNumber: number,
          title: '${entry.$1} #$number',
        ),
    ];
  }

  @override
  void close() {}
}
