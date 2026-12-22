import 'package:fushi_engine/media/video/metadata/video_metadata_json.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_languages.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_transport.dart';
import 'package:http/http.dart' as http;

/// Bangumi v0 公开动画目录。独立于追番授权，不读取账号、不向发现页提供搜索。
class BangumiVideoMetadataProvider implements VideoMetadataProvider {
  BangumiVideoMetadataProvider({
    http.Client? client,
    this.language = kFallbackVideoMetadataLocale,
    this.followOriginalLanguage = false,
  }) : _http = VideoMetadataHttpClient(client: client);

  final VideoMetadataHttpClient _http;
  final String language;
  final bool followOriginalLanguage;
  static const Map<String, String> _headers = <String, String>{
    'User-Agent': 'hajisensai/Fushi/1.0 (https://github.com/hajisensai/Fushi)',
    'Accept': 'application/json',
  };

  @override
  VideoMetadataProviderKind get providerKind =>
      VideoMetadataProviderKind.bangumi;
  @override
  bool get isAvailable => true;
  @override
  void close() => _http.close();

  Future<Map<String, Object?>> _request(
    String path, {
    Map<String, String>? query,
    String? keyword,
  }) async {
    final Uri uri = Uri.https('api.bgm.tv', '/v0/$path', query);
    final String operation = 'Bangumi $path';
    final VideoMetadataHttpResponse response = keyword == null
        ? await _http.get(
            uri,
            headers: _headers,
            operation: operation,
            cacheKey: uri.toString(),
          )
        : await _http.postJson(
            uri,
            headers: _headers,
            operation: operation,
            cacheKey: '$uri:$keyword',
            body: <String, Object?>{
              'keyword': keyword,
              'sort': 'match',
              'filter': <String, Object?>{
                'type': <int>[2],
              },
            },
          );
    return response.decodeJsonObject(operation: operation);
  }

  static List<Object?> _rows(Map<String, Object?> page) {
    final Object? rows = page['data'];
    if (rows is! List<Object?>) {
      throw const VideoMetadataNetworkException(
        'Bangumi returned an invalid page',
      );
    }
    return rows;
  }

  String? _title(Map<String, Object?> row) {
    final String? original = metadataString(row['name']);
    final String? translated = metadataString(row['name_cn']);
    return !followOriginalLanguage &&
            VideoMetadataLanguages(language).preferBangumiTranslation
        ? translated ?? original
        : original ?? translated;
  }

  static Iterable<String> _aliases(Map<String, Object?> row) sync* {
    for (final Object? entry in metadataList(row['infobox'])) {
      final Map<String, Object?>? field = metadataObject(entry);
      if (field == null || field['key'] != '别名') continue;
      for (final Object? alias in metadataList(field['value'])) {
        final String? text = metadataString(metadataObject(alias)?['v']);
        if (text != null) yield text;
      }
    }
  }

  static int? _positive(Object? value) =>
      value is int && value > 0 ? value : null;

  static int? _wholeNumber(double? value) =>
      value != null && value.isFinite && value == value.floorToDouble()
      ? value.toInt()
      : null;

  /// 条目内集号（1..n）。Bangumi 的 `ep` 才是它；`sort` 是可以跨季连续、也可以从 0
  /// 起编的展示编号（续作常见 ep=1 / sort=26），只作 `absoluteNumber`。`ep` 缺失或为
  /// 0 时 API 没给条目内编号，才退回 `sort`。
  static int? _subjectEpisodeNumber({
    required double? ep,
    required int? absolute,
  }) {
    if (ep != null && ep != 0) {
      final int? number = _wholeNumber(ep);
      return number != null && number > 0 ? number : null;
    }
    return absolute != null && absolute > 0 ? absolute : null;
  }

  VideoMetadataWork? _work(Map<String, Object?> row) {
    final int? id = _positive(row['id']);
    final String? title = _title(row);
    if (row['type'] != 2 || id == null || title == null) return null;
    final String? original = metadataString(row['name']);
    final String? date = metadataString(row['date']);
    final Map<String, Object?>? rating = metadataObject(row['rating']);
    final Map<String, Object?>? images = metadataObject(row['images']);
    final String? cover =
        metadataString(images?['large']) ?? metadataString(images?['common']);
    final String? platform = metadataString(row['platform']);
    return VideoMetadataWork(
      provider: providerKind,
      kind:
          platform == '剧场版' ||
              platform == '劇場版' ||
              platform?.toLowerCase() == 'movie'
          ? VideoMetadataMediaKind.movie
          : VideoMetadataMediaKind.tv,
      title: title,
      originalTitle: original,
      aliases: metadataUniqueStrings(<String?>[
        original,
        metadataString(row['name_cn']),
        ..._aliases(row),
      ]).where((String s) => s != title).toList(),
      plot: metadataStripHtml(metadataString(row['summary'])),
      year: metadataYear(date),
      premiered: date,
      rating: metadataDouble(rating?['score']),
      ratingVotes: metadataInt(rating?['total']),
      episodeCount: _positive(row['eps']) ?? _positive(row['total_episodes']),
      keywords: metadataUniqueStrings(<String?>[
        for (final Object? tag in metadataList(row['tags']))
          metadataString(metadataObject(tag)?['name']),
      ]),
      ids: <VideoMetadataId>[
        VideoMetadataId(type: providerKind.name, value: '$id', isDefault: true),
      ],
      images: <VideoMetadataImage>[
        if (cover != null && Uri.tryParse(cover)?.scheme == 'https')
          VideoMetadataImage(
            kind: VideoMetadataImageKind.cover,
            url: cover,
            provider: providerKind,
          ),
      ],
      rawPayload: row,
    );
  }

  @override
  Future<List<VideoMetadataWork>> search(
    VideoMetadataSearchRequest request,
  ) async {
    final String keyword = request.title.trim();
    if (keyword.isEmpty || request.limit <= 0) {
      return const <VideoMetadataWork>[];
    }
    final List<Object?> data = _rows(
      await _request(
        'search/subjects',
        query: <String, String>{
          'limit': '${request.limit.clamp(1, 50)}',
          'offset': '0',
        },
        keyword: keyword,
      ),
    );
    final Map<String, VideoMetadataWork> unique = <String, VideoMetadataWork>{};
    for (final Object? node in data) {
      final Map<String, Object?>? item = metadataObject(node);
      if (item == null) continue;
      final VideoMetadataWork? work = _work(item);
      if (work == null || work.kind != request.mediaKind) continue;
      unique[work.ids.single.value] = work;
      if (unique.length == request.limit) break;
    }
    return unique.values.toList();
  }

  int? _id(VideoMetadataLookup lookup) {
    if (lookup.provider != providerKind ||
        !RegExp(r'^[1-9][0-9]*$').hasMatch(lookup.externalId)) {
      return null;
    }
    return int.tryParse(lookup.externalId);
  }

  @override
  Future<VideoMetadataWork?> fetchWork(VideoMetadataLookup lookup) async {
    final int? id = _id(lookup);
    if (id == null) return null;
    try {
      final Map<String, Object?> item = await _request('subjects/$id');
      if (item['id'] != id) {
        throw const VideoMetadataNetworkException(
          'Bangumi subject identity mismatch',
        );
      }
      if (item['type'] != 2) return null;
      return _work(item) ??
          (throw const VideoMetadataNetworkException('Invalid Bangumi anime'));
    } on VideoMetadataNetworkException catch (error) {
      if (error.statusCode == 404) return null;
      rethrow;
    }
  }

  @override
  Future<List<VideoMetadataSeason>> fetchSeasons(
    VideoMetadataLookup lookup,
  ) async {
    final VideoMetadataWork? work = await fetchWork(lookup);
    if (work == null || work.kind == VideoMetadataMediaKind.movie) {
      return const <VideoMetadataSeason>[];
    }
    return <VideoMetadataSeason>[
      VideoMetadataSeason(
        seasonNumber: 1,
        title: work.title,
        year: work.year,
        airDate: work.premiered,
        episodeCount: work.episodeCount,
        ids: work.ids,
        images: work.images,
      ),
    ];
  }

  @override
  Future<List<VideoMetadataEpisode>> fetchEpisodes(
    VideoMetadataLookup lookup, {
    required int seasonNumber,
  }) async {
    final int? id = _id(lookup);
    if (id == null ||
        seasonNumber != 1 ||
        lookup.mediaKind == VideoMetadataMediaKind.movie) {
      return const <VideoMetadataEpisode>[];
    }
    final Map<int, VideoMetadataEpisode> episodes =
        <int, VideoMetadataEpisode>{};
    final Set<int> conflicts = <int>{};
    int offset = 0;
    for (int page = 0; page < 100; page++) {
      final Map<String, Object?> payload = await _request(
        'episodes',
        query: <String, String>{
          'subject_id': '$id',
          'type': '0',
          'limit': '100',
          'offset': '$offset',
        },
      );
      final List<Object?> rows = _rows(payload);
      for (final Object? node in rows) {
        final Map<String, Object?>? row = metadataObject(node);
        if (row == null || row['type'] != 0 || row['subject_id'] != id) {
          continue;
        }
        final int? epId = _positive(row['id']);
        final double? sort = metadataDouble(row['sort']);
        final String? title = _title(row);
        final int? absolute = _wholeNumber(sort);
        final int? number = _subjectEpisodeNumber(
          ep: metadataDouble(row['ep']),
          absolute: absolute,
        );
        // 非整数 SP 不得截断成相邻正片；同号不同身份也不猜。
        if (epId == null ||
            (sort != null && absolute == null) ||
            number == null ||
            title == null) {
          continue;
        }
        if (conflicts.contains(number)) continue;
        if (episodes[number] != null &&
            episodes[number]?.ids.single.value != '$epId') {
          episodes.remove(number);
          conflicts.add(number);
          continue;
        }
        final String? aired = metadataString(row['airdate']);
        episodes[number] = VideoMetadataEpisode(
          seasonNumber: 1,
          episodeNumber: number,
          absoluteNumber: absolute,
          title: title,
          plot: metadataString(row['desc']),
          airDate: aired,
          year: metadataYear(aired),
          ids: <VideoMetadataId>[
            VideoMetadataId(
              type: 'bangumi_episode',
              value: '$epId',
              isDefault: true,
            ),
          ],
        );
      }
      offset += rows.length;
      final int? total = metadataInt(payload['total']);
      if (total == null ? rows.length < 100 : offset >= total) {
        return episodes.values.toList()..sort(
          (VideoMetadataEpisode a, VideoMetadataEpisode b) =>
              a.episodeNumber.compareTo(b.episodeNumber),
        );
      }
      if (rows.isEmpty) break;
    }
    throw const VideoMetadataNetworkException(
      'Incomplete Bangumi episode pagination',
    );
  }
}
