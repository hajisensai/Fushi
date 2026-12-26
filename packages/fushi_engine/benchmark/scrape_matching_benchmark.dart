// 视频刮削匹配的大库耗时基线（#5557）：身份判定、来源池、资料合并、逐集匹配、链接落位各占多少，
// 以及它们在一整轮刮削（假资料源、真落库）里的占比。
//
// 用法（packages/fushi_engine 下）：
//   dart run benchmark/scrape_matching_benchmark.dart [作品数=500] [每部集数=24] [整轮作品数=100]
//
// 合成库：每部作品一个合集，每集一个带 AniDB 身份的文件，AniDB / TMDB 各有同名同播出日的
// 整季资料与 40 条演职员。各阶段先整库预热一遍，再跑 5 遍取中位数；整轮只跑一遍（第二遍就是
// 重刮，路径不同）。
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/anidb_ed2k.dart';
import 'package:fushi_engine/media/video/metadata/anidb_hash_identity_service.dart';
import 'package:fushi_engine/media/video/metadata/anidb_udp_file_client.dart';
import 'package:fushi_engine/media/video/metadata/anime_identity_mapping.dart';
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/media/video/metadata/tmdb_episode_matcher.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_merge.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_episode_linker.dart';
import 'package:fushi_engine/media/video/metadata/video_scrape_identity_policy.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_config.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_coordinator.dart';
import 'package:fushi_engine/media/video/metadata/video_source_scrape_task.dart';
import 'package:fushi_engine/media/video/metadata/video_source_work_planner.dart';
import 'package:fushi_engine/media/video/scraper/title_normalizer.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:path/path.dart' as p;

const VideoMetadataProviderKind _anidb = VideoMetadataProviderKind.anidb;
const VideoMetadataProviderKind _tmdb = VideoMetadataProviderKind.tmdb;

Future<void> main(List<String> args) async {
  int arg(int index, int fallback) =>
      args.length > index ? int.parse(args[index]) : fallback;
  final int works = arg(0, 500);
  final int episodes = arg(1, 24);
  final int fullRunWorks = arg(2, 100);
  FushiCompute.require();
  rootRegistry.registerRoots(StorageRootTable.none);
  stdout.writeln(
    '${Platform.operatingSystem} dart ${Platform.version.split(' ').first}, '
    '${Platform.numberOfProcessors} logical cpus',
  );

  final List<_Sample> library = <_Sample>[
    for (int i = 0; i < works; i++) _Sample(i, episodes),
  ];
  _report('大库 $works 部 × $episodes 集', library);
  for (final int count in <int>[500, 1000, 2000]) {
    _report('长篇 1 部 × $count 集', <_Sample>[_Sample(0, count)]);
  }
  // 文件名全错位：每个成员都要改一次季集。
  for (final int count in <int>[500, 1000, 2000]) {
    _report('长篇 1 部 × $count 集，文件名全不符', <_Sample>[_Sample(0, count, shift: 1)]);
  }
  // 标题与播出日都对不上：四轮全跑满，最后靠顺序兜底。
  for (final int count in <int>[500, 1000, 2000]) {
    _report('长篇 1 部 × $count 集，标题日期都对不上', <_Sample>[
      _Sample(0, count, foreignTmdb: true),
    ]);
  }
  await _fullRun(fullRunWorks, episodes);
}

/// 一部作品：本地合集 + 文件身份 + 两家资料。[shift] = 文件名集号比真实集号大多少；
/// [foreignTmdb] = TMDB 只有第 1 集对得上，其余换了标题、没有播出日。
class _Sample {
  _Sample(
    this.index,
    this.episodes, {
    this.shift = 0,
    this.foreignTmdb = false,
  });

  final int index;
  final int episodes;
  final int shift;
  final bool foreignTmdb;

  String get title => 'Sample Series ${_word(index)}';

  static String _word(int n) => String.fromCharCodes(<int>[
    65 + n % 26,
    97 + n ~/ 26 % 26,
    97 + n ~/ 676 % 26,
    97 + n * 7 % 26,
  ]);

  static String episodeTitle(int work, int n) =>
      'The ${_word(work * 31 + n)} of ${_word(n * 17 + work)} $n';

  static String airDate(int n) => DateTime.utc(
    2001,
  ).add(Duration(days: 7 * n)).toIso8601String().substring(0, 10);

  String uid(int n) => 'w$index-e$n';

  late final VideoSourceScrapeWork work = VideoSourceScrapeWork(
    source: null,
    title: title,
    collection: MediaCollectionRow(
      id: index + 1,
      name: title,
      collectionType: 'playlist',
      sortOrder: 0,
      createdAt: 1,
      orderUpdatedAt: 1,
      origin: 'user',
      organizeAliases: '',
    ),
    members: <VideoBookRow>[
      for (int n = 1; n <= episodes; n++)
        VideoBookRow(
          bookUid: uid(n),
          title: title,
          videoPath: rootRegistry.toStored(
            '/bench/$title/$title S01E${n + shift}.mkv',
          ),
          lastPositionMs: 0,
          currentEpisode: 0,
        ),
    ],
  );

  late final VideoScrapeHashEvidence evidence = VideoScrapeHashEvidence(
    animeId: index + 1,
    titles: <String>[title],
    identities: <String, AnidbFileIdentity>{
      for (int n = 1; n <= episodes; n++) uid(n): identity(n),
    },
  );

  AnidbFileIdentity identity(int n) => AnidbFileIdentity(
    fileId: index * 10000 + n,
    animeId: index + 1,
    episodeId: index * 10000 + n,
    episodeNumber: '$n',
    romajiTitle: title,
    kanjiTitle: '',
    englishTitle: '',
    episodeTitle: episodeTitle(index, n),
    episodeRomajiTitle: '',
    episodeKanjiTitle: '',
    animeType: 'TV Series',
  );

  late final VideoMetadataWork anidb = _metadata(_anidb);
  late final VideoMetadataWork tmdb = _metadata(_tmdb);

  VideoMetadataWork _metadata(VideoMetadataProviderKind provider) =>
      VideoMetadataWork(
        provider: provider,
        kind: VideoMetadataMediaKind.tv,
        title: title,
        plot: 'Plot of $title',
        episodeCount: episodes,
        ids: <VideoMetadataId>[
          VideoMetadataId(
            type: provider.name,
            value: '${index + 1}',
            isDefault: true,
          ),
        ],
        credits: <VideoMetadataCredit>[
          for (int i = 0; i < 40; i++)
            VideoMetadataCredit(
              kind: VideoMetadataCreditKind.voiceActor,
              person: VideoMetadataPerson(name: 'Person ${_word(i * 13)} $i'),
              character: VideoMetadataCharacter(name: 'Role ${_word(i)} $i'),
              roleName: 'Role ${_word(i)} $i',
              language: 'ja',
              order: i,
            ),
        ],
        seasons: <VideoMetadataSeason>[
          VideoMetadataSeason(
            seasonNumber: 1,
            title: 'Season 1',
            episodeCount: episodes,
            episodes: <VideoMetadataEpisode>[
              for (int n = 1; n <= episodes; n++)
                VideoMetadataEpisode(
                  seasonNumber: 1,
                  episodeNumber: n,
                  title: provider == _tmdb && foreignTmdb && n > 1
                      ? 'Kapitel ${_word(n * 53)}${_word(n * 7 + 5)} nr $n'
                      : episodeTitle(index, n),
                  airDate: provider == _tmdb && foreignTmdb && n > 1
                      ? null
                      : airDate(n),
                  ids: <VideoMetadataId>[
                    VideoMetadataId(
                      type: provider.name,
                      value: '${index * 10000 + n}',
                    ),
                  ],
                ),
            ],
          ),
        ],
      );
}

/// 一部作品走完各阶段时留下的中间结果，喂给下一阶段。
class _Staged {
  _Staged(this.sample);

  final _Sample sample;
  late VideoScrapeAnidbLinkSources sources;
  late VideoMetadataWork merged;
  late AnidbEpisodeLinkOutcome linked;
}

void _report(String name, List<_Sample> samples) {
  final List<_Staged> staged = <_Staged>[
    for (final _Sample sample in samples) _Staged(sample),
  ];
  for (final _Sample sample in samples) {
    (sample.work, sample.evidence, sample.anidb, sample.tmdb);
  }
  final Map<String, void Function(_Staged)> stages =
      <String, void Function(_Staged)>{
        '身份判定（身份 / 哈希 / 季 / 年）': _identity,
        '来源池': (_Staged s) => s.sources = mergeAnidbWorkLinkSources(
          collectAnidbLinkSources(s.sample.work, s.sample.evidence),
          <AnidbWorkSeasonTitles>[
            for (final VideoMetadataSeason season in s.sample.anidb.seasons)
              (season: season, aliases: const <int, List<String>>{}),
          ],
        ),
        '资料合并（supplementVideoMetadata）': (_Staged s) =>
            s.merged = supplementVideoMetadata(s.sample.anidb, s.sample.tmdb),
        '逐集匹配（linkAnidbEpisodesToTmdb）': (_Staged s) => s.linked =
            linkAnidbEpisodesToTmdb(s.merged, s.sample.tmdb, s.sources.regular),
        '  其中标题归一化 + 相似度矩阵（Rust）': (_Staged s) {
          final List<String> titles = TitleNormalizer.normalizeAll(<String>[
            for (final TmdbEpisodeMatchSource source in s.sources.regular)
              ...source.titles,
          ]);
          TitleNormalizer.similarityNormalizedMatrix(
            titles,
            TitleNormalizer.normalizeAll(<String>[
              for (final VideoMetadataEpisode episode
                  in s.sample.tmdb.seasons.first.episodes)
                episode.title,
            ]),
          );
        },
        '链接落位（applyAnidbEpisodeLinks）': (_Staged s) => applyAnidbEpisodeLinks(
          s.sample.work,
          s.sample.evidence,
          s.linked.links,
          s.linked.specialLinks,
          const <String, (int, int)>{},
          AssignedDirectorySeasons.none,
          <SourceScrapeIssue>[],
        ),
        '演职员写法桥（fromWorks，发现页用）': (_Staged s) =>
            VideoMetadataCreditNameBridge.fromWorks(<VideoMetadataWork>[
              s.sample.anidb,
              s.sample.tmdb,
            ]),
      };
  stdout.writeln('\n## $name');
  for (final MapEntry<String, void Function(_Staged)> stage in stages.entries) {
    final List<int> runs = <int>[];
    for (int run = 0; run < 6; run++) {
      final Stopwatch watch = Stopwatch()..start();
      staged.forEach(stage.value);
      if (run > 0) runs.add(watch.elapsedMicroseconds);
    }
    runs.sort();
    stdout.writeln('${_ms(runs[2])} ms  ${stage.key}');
  }
}

void _identity(_Staged s) {
  final VideoSourceScrapeWork work = s.sample.work;
  final VideoNameInfo parsed = parseVideoFilename(
    p.basename(storedPathNamingText(work.members.first.videoPath)),
  );
  videoScrapeSearchSeason(
    work,
    parsed,
    judgeVideoSeasons(
      videoScrapeFileKeys(
        work,
        const <String, int>{},
        AssignedDirectorySeasons.none,
      ),
      VideoSeasonEvidence(localTitle: work.title),
    ).keys,
    AssignedDirectorySeasons.none,
  );
  videoScrapeParsedYear(work);
  final CanonicalScrapeIdentityDecision canonical =
      evaluateCanonicalScrapeIdentity(
        selectedProvider: _anidb,
        kind: VideoMetadataMediaKind.tv,
        confirmedLookup: null,
        storedPrimary: null,
        storedLookups: const <VideoMetadataLookup>[],
        nfo: null,
      );
  evaluateHashAgainstCanonical(
    work: work,
    selectedProvider: _anidb,
    kind: VideoMetadataMediaKind.tv,
    canonicalLookup: canonical.canonicalLookup,
    hasExplicitId: false,
    evidence: s.sample.evidence,
  );
}

String _ms(int micros) => (micros / 1000).toStringAsFixed(2).padLeft(10);

/// 整轮刮削：文件库 + 临时目录里的空文件 + 即答的假资料源。没有网络等待与哈希计算，
/// 真实一轮只会更慢，这里的占比是匹配计算的上界。
Future<void> _fullRun(int works, int episodes) async {
  final Directory dir = await Directory.systemTemp.createTemp('scrape-bench-');
  // 新建的临时库：不跑任何升级段，不需要偏好登记表；基准自己的一次性库，不归只读门。
  final FushiDatabase db = FushiDatabase.openExecutor(
    NativeDatabase(File(p.join(dir.path, 'bench.db'))),
    access: const StorageWriteAccess.exempt('基准：临时目录里的一次性库'),
    hostContext: DatabaseHostContext(
      resolveRoots: () async => StorageRootTable.none,
      prefRegistry: PrefKeyRegistry(const <PrefKeyDef>[]),
      legacyHints: LegacyRootHints.none,
    ),
  );
  // 开库宿主绑定库里定义的根：来源落库后，文件路径按 `fushi-src://` 收编，与生产同形。
  final DatabaseRootsBinding roots = await bindDatabaseDefinedRoots(db);
  try {
    final List<_Sample> samples = <_Sample>[
      for (int i = 0; i < works; i++) _Sample(i, episodes),
    ];
    final String root = p.join(dir.path, 'Library');
    final int sourceId = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'bench',
        mediaKind: 'video',
        rootPath: root,
        createdAt: 1,
      ),
    );
    final Map<String, AnidbFileIdentity> identities =
        <String, AnidbFileIdentity>{};
    for (final _Sample sample in samples) {
      final Directory folder = await Directory(
        p.join(root, sample.title),
      ).create(recursive: true);
      final int collectionId = await db.createMediaCollection(
        sample.title,
        collectionType: 'playlist',
      );
      for (int n = 1; n <= episodes; n++) {
        final File file = File(
          p.join(folder.path, '${sample.title} S01E$n.mkv'),
        );
        await file.writeAsBytes(const <int>[0]);
        identities[file.path] = sample.identity(n);
        await db.upsertVideoBook(
          VideoBooksCompanion(
            bookUid: Value<String>(sample.uid(n)),
            title: Value<String>(sample.title),
            videoPath: Value<StoredPath?>(rootRegistry.toStored(file.path)),
            sourceId: Value<int?>(sourceId),
          ),
        );
        await db.addToCollection(collectionId, MediaKind.video, sample.uid(n));
      }
    }
    await db.upsertVideoSourceScrapeSettings(
      VideoSourceScrapeSettingsCompanion.insert(
        sourceId: Value<int>(sourceId),
        writeNfo: const Value<bool>(false),
        writeImages: const Value<bool>(false),
        fanartEnabled: const Value<bool>(false),
        updatedAt: 1,
      ),
    );
    final _InstantHashService hash = _InstantHashService(identities);
    final VideoSourceScrapeCoordinator coordinator =
        VideoSourceScrapeCoordinator(
          database: db,
          config: const VideoSourceScrapeGlobalConfig(),
          hashIdentityService: hash,
          registry: VideoMetadataProviderRegistry(<VideoMetadataProvider>[
            _InstantProvider(_anidb, samples),
            _InstantProvider(_tmdb, samples),
          ]),
        );
    final Stopwatch watch = Stopwatch()..start();
    final SourceScrapeReport report = await coordinator.scrapeSource(
      (await db.getMediaSourceById(sourceId))!,
      cancellationToken: VideoSourceScrapeCancellationToken(),
      onProgress: (_) {},
    );
    watch.stop();
    stdout
      ..writeln('\n## 整轮刮削 $works 部 × $episodes 集（假资料源、文件库落库）')
      ..writeln(
        '${_ms(watch.elapsedMicroseconds)} ms  '
        '成功 ${report.succeededWorks} / ${report.totalWorks}',
      );
    coordinator.close();
    hash.close();
  } finally {
    await roots.cancel(forgetRoots: true);
    await db.close();
    await dir.delete(recursive: true);
  }
}

class _InstantProvider implements VideoMetadataProvider {
  _InstantProvider(this.providerKind, List<_Sample> samples)
    : _works = <String, VideoMetadataWork>{
        for (final _Sample sample in samples)
          '${sample.index + 1}': providerKind == _anidb
              ? sample.anidb
              : sample.tmdb,
      };

  @override
  final VideoMetadataProviderKind providerKind;
  final Map<String, VideoMetadataWork> _works;

  @override
  bool get isAvailable => true;

  @override
  Future<List<VideoMetadataWork>> search(
    VideoMetadataSearchRequest request,
  ) async => <VideoMetadataWork>[
    for (final VideoMetadataWork work in _works.values)
      if (work.title == request.title) work,
  ];

  @override
  Future<VideoMetadataWork?> fetchWork(VideoMetadataLookup lookup) async =>
      _works[lookup.externalId];

  @override
  Future<List<VideoMetadataSeason>> fetchSeasons(
    VideoMetadataLookup lookup,
  ) async =>
      _works[lookup.externalId]?.seasons ?? const <VideoMetadataSeason>[];

  @override
  Future<List<VideoMetadataEpisode>> fetchEpisodes(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
  }) async =>
      _works[lookup.externalId]?.seasons.first.episodes ??
      const <VideoMetadataEpisode>[];

  @override
  void close() {}
}

class _InstantHashService extends AnidbHashIdentityService {
  _InstantHashService(this.identities)
    : super(
        enabled: true,
        config: const AnidbUdpConfig(
          username: 'bench',
          password: 'bench',
          apiKey: 'bench',
          clientName: 'bench',
          clientVersion: 1,
        ),
      );

  final Map<String, AnidbFileIdentity> identities;

  @override
  bool get isConfigured => true;

  @override
  Future<AnidbHashIdentityResult> identifyFile(
    String path, {
    bool Function()? isCancelled,
    void Function(int, int)? onProgress,
  }) async {
    final AnidbFileIdentity identity = identities[path]!;
    return AnidbHashIdentityResult(
      status: AnidbHashIdentityStatus.matched,
      hash: AnidbEd2kHash(
        ed2k: '0123456789abcdef0123456789abcdef',
        size: 1,
        modifiedAt: DateTime(2026),
        changedAt: DateTime(2026),
      ),
      identity: identity,
      mapping: AnimeIdentityMappingResult(
        anidbId: identity.animeId,
        malIds: const <int>{},
      ),
    );
  }
}
