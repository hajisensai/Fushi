/// 一批刮削里，几个来源共用一张卡片（混来源合集）时能共用的东西。
///
/// 卡片是整个合集的，刮削却一个来源一个来源地做。后一个来源不重新识别作品、不重新联网，但它的
/// 成员该落在哪一集、哪些绑定要保，都得按它自己的文件和库里此刻的样子重算：拿前一个来源算好的
/// 映射来用，它没有指定过的文件就只能按裸文件名落。
library;

import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_resolver.dart';

/// 一批里已经定下来的一部作品，键是 `VideoSourceScrapeWork.stableKey`。
class VideoScrapeBatchWork {
  final Map<String, Object?> _answers = <String, Object?>{};

  /// 这一批已经认定它是哪一部；还没认出来时为 null。
  VideoMetadataLookup? identity;

  /// 这张卡片用的来源级资料语言；`locale` 为 null = 跟随全局。卡片只有一份，各来源语言不同时
  /// 都用先刮的那个来源的，不然一张卡片上会混着几种语言。还没开始刮时为 null。
  ({String? locale})? language;

  /// 先刮的来源带的本地 NFO：后面的来源自己没有 NFO 时，它写的字段仍然算数。
  VideoMetadataWork? nfo;

  /// 补充源（TMDB）的完整答案；`metadata` 为 null = 那边没有这部。还没问过、或没取全时为 null。
  ({VideoMetadataWork? metadata})? supplement;

  /// [source] 的各家资料源，问过的不再问。
  VideoMetadataProviderRegistry cached(VideoMetadataProviderRegistry source) =>
      VideoMetadataProviderRegistry(<VideoMetadataProvider>[
        for (final VideoMetadataProvider provider in source.providers)
          CachedVideoMetadataProvider(provider, _answers),
      ]);
}

/// 记住 [source] 答过的每一次请求。出错的不记：那不是答案，下次照样去问。
///
/// 各项可选能力都声明有，[source] 没有时给空答案，与没有这个能力同义。
class CachedVideoMetadataProvider
    implements
        VideoMetadataProvider,
        VideoMetadataEpisodeGroupProvider,
        VideoMetadataEpisodeAliasProvider,
        VideoMetadataRelationsProvider,
        VideoMetadataExtrasProvider {
  CachedVideoMetadataProvider(this.source, this._answers);

  final VideoMetadataProvider source;
  final Map<String, Object?> _answers;

  Future<T> _once<T>(
    String request,
    List<Object?> arguments,
    Future<T> Function() ask,
  ) async {
    final String key = <Object?>[
      source.providerKind.name,
      request,
      ...arguments,
    ].join('\n');
    if (_answers.containsKey(key)) return _answers[key] as T;
    final T answer = await ask();
    _answers[key] = answer;
    return answer;
  }

  static List<Object?> _of(VideoMetadataLookup lookup) => <Object?>[
    lookup.externalId,
    lookup.mediaKind.name,
    lookup.episodeGroupId,
  ];

  @override
  VideoMetadataProviderKind get providerKind => source.providerKind;

  @override
  bool get isAvailable => source.isAvailable;

  @override
  Future<List<VideoMetadataWork>> search(VideoMetadataSearchRequest request) =>
      _once('search', <Object?>[
        request.title,
        request.mediaKind.name,
        request.year,
        request.seasonNumber,
        request.limit,
        request.includeAdult,
      ], () => source.search(request));

  @override
  Future<VideoMetadataWork?> fetchWork(VideoMetadataLookup lookup) =>
      _once('work', _of(lookup), () => source.fetchWork(lookup));

  @override
  Future<List<VideoMetadataSeason>> fetchSeasons(VideoMetadataLookup lookup) =>
      _once('seasons', _of(lookup), () => source.fetchSeasons(lookup));

  @override
  Future<List<VideoMetadataEpisode>> fetchEpisodes(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
  }) => _once('episodes', <Object?>[
    ..._of(lookup),
    seasonNumber,
  ], () => source.fetchEpisodes(lookup, seasonNumber: seasonNumber));

  @override
  Future<VideoMetadataLookup?> resolveEpisodeGroup(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
    int? episodeCount,
  }) async => switch (source) {
    final VideoMetadataEpisodeGroupProvider provider => await _once(
      'group',
      <Object?>[..._of(lookup), seasonNumber, episodeCount],
      () => provider.resolveEpisodeGroup(
        lookup,
        seasonNumber: seasonNumber,
        episodeCount: episodeCount,
      ),
    ),
    _ => null,
  };

  @override
  Future<List<VideoMetadataEpisodeGroupSummary>> listEpisodeGroups(
    VideoMetadataLookup lookup,
  ) async => switch (source) {
    final VideoMetadataEpisodeGroupProvider provider => await _once(
      'groups',
      _of(lookup),
      () => provider.listEpisodeGroups(lookup),
    ),
    _ => const <VideoMetadataEpisodeGroupSummary>[],
  };

  @override
  Future<Map<int, List<String>>> fetchEpisodeTitleAliases(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
  }) async => switch (source) {
    final VideoMetadataEpisodeAliasProvider provider => await _once(
      'aliases',
      <Object?>[..._of(lookup), seasonNumber],
      () =>
          provider.fetchEpisodeTitleAliases(lookup, seasonNumber: seasonNumber),
    ),
    _ => const <int, List<String>>{},
  };

  @override
  Future<List<VideoMetadataLookup>> fetchPrequels(
    VideoMetadataLookup lookup,
  ) async => switch (source) {
    final VideoMetadataRelationsProvider provider => await _once(
      'prequels',
      _of(lookup),
      () => provider.fetchPrequels(lookup),
    ),
    _ => const <VideoMetadataLookup>[],
  };

  @override
  Future<List<VideoMetadataExtra>> fetchExtras(
    VideoMetadataLookup lookup,
  ) async => switch (source) {
    final VideoMetadataExtrasProvider provider => await _once(
      'extras',
      _of(lookup),
      () => provider.fetchExtras(lookup),
    ),
    _ => const <VideoMetadataExtra>[],
  };

  @override
  void close() => source.close();
}
