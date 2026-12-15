import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/video/discovery/video_discovery_provider.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_engine/utils/net/app_user_agent.dart';

const int kMaximumSubtitleDownloadBytes = 64 * 1024 * 1024;

/// Fushi 的大类语言码 → OpenSubtitles 认得的 BCP-47 码（BUG-1846）。
///
/// Fushi 内部字幕语言只分到大类（`ja`/`zh`/`en`/`ko`，见 `kJimakuLanguageCodes`——
/// Jimaku 侧靠文件名启发式识别，本来就分不了地区）。而 OpenSubtitles 的语言表
/// （`GET /infos/languages`，105 个码）里**没有裸 `zh`**，只有 `zh-cn` / `zh-tw` /
/// `zh-ca`：把大类码原样发过去，中文字幕恒定搜不到。
///
/// 只有带地区码的语言家族需要展开——实测该表里带地区的仅 `az` / `pt` / `tm` / `zh`
/// 四族，`ja` `en` `ko` `es` `fr` `de` `it` `ru` `th` `vi` `id` `ar` `nl` `tr` 均有裸码，
/// 原样透传即可。这里只登记 Fushi 值域可能产生的那两族，其余交给服务端裁决，不在
/// 客户端擅自丢弃。
const Map<String, List<String>> kOpenSubtitlesLanguageExpansions =
    <String, List<String>>{
      'zh': <String>['zh-cn', 'zh-tw'],
      'pt': <String>['pt-br', 'pt-pt'],
    };

/// 把语言偏好归一成 OpenSubtitles 能接受的值域。纯函数，便于单测。
///
/// 大类码展开成该族的具体地区码（`zh` → `zh-cn,zh-tw`），其余小写后原样保留；结果去重
/// 并**排序**——API 对未规范化的 query 会回 301 重定向到规范 URL，排好序能省掉这次多余
/// 往返。
List<String> normalizeOpenSubtitlesLanguages(Iterable<String> languages) {
  final Set<String> out = <String>{};
  for (final String raw in languages) {
    final String code = raw.trim().toLowerCase();
    if (code.isEmpty) continue;
    final List<String>? expansion = kOpenSubtitlesLanguageExpansions[code];
    if (expansion == null) {
      out.add(code);
    } else {
      out.addAll(expansion);
    }
  }
  final List<String> sorted = out.toList()..sort();
  return List<String>.unmodifiable(sorted);
}

class OpenSubtitlesConfig {
  OpenSubtitlesConfig({
    required this.apiKey,
    this.username,
    this.password,
    String? userAgent,
    Uri? baseUrl,
    this.enabled = true,
    this.priority = 200,
    this.allowInsecureHttp = false,
  }) : userAgent = _resolveUserAgent(userAgent),
       baseUrl = baseUrl ?? Uri.parse('https://api.opensubtitles.com/api/v1') {
    if (this.baseUrl.host.isEmpty ||
        this.baseUrl.hasQuery ||
        this.baseUrl.userInfo.isNotEmpty ||
        this.baseUrl.hasFragment) {
      throw ArgumentError(
        'OpenSubtitles base URL must have a host and no query, user info, or '
        'fragment',
      );
    }
    if (this.baseUrl.scheme != 'https' &&
        !(this.baseUrl.scheme == 'http' &&
            (allowInsecureHttp || _isLoopback(this.baseUrl.host)))) {
      throw ArgumentError(
        'OpenSubtitles base URL must use HTTPS unless insecure HTTP is '
        'explicitly allowed or the host is loopback',
      );
    }
  }

  /// 「用户从没配置过」的规范表示：启用，走内置应用密钥。
  ///
  /// 这是本设置项默认值的**唯一**真相源——偏好读取、设置页列表状态、详情页草稿初值
  /// 都取这里。BUG-2429 的根因就是这三处各自写了一份默认，且详情页那份把 `enabled`
  /// 写成了 false。
  factory OpenSubtitlesConfig.unconfigured() => OpenSubtitlesConfig(apiKey: '');

  factory OpenSubtitlesConfig.fromJson(Map<String, Object?> json) {
    final String? rawBaseUrl = json['baseUrl'] as String?;
    return OpenSubtitlesConfig(
      apiKey: json['apiKey'] as String? ?? '',
      username: json['username'] as String?,
      password: json['password'] as String?,
      userAgent: json['userAgent'] as String?,
      baseUrl: rawBaseUrl == null || rawBaseUrl.trim().isEmpty
          ? null
          : Uri.parse(rawBaseUrl),
      enabled: json['enabled'] is bool ? json['enabled']! as bool : true,
      priority: json['priority'] is int ? json['priority']! as int : 200,
      allowInsecureHttp: json['allowInsecureHttp'] is bool
          ? json['allowInsecureHttp']! as bool
          : false,
    );
  }

  /// 缺省 / 存量旧默认值都归一到当前 app 身份；用户自填的 UA 原样保留。
  ///
  /// `video_subtitle_opensubtitles_config` 是把整个配置序列化成 JSON 存的，所以
  /// 光改构造默认值改不动已落盘的 `Hibiki v1`——那条 UA 会一直发出去。
  static String _resolveUserAgent(String? raw) {
    final String trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty ||
        trimmed == kLegacyOpenSubtitlesUserAgent ||
        trimmed == fushiUserAgent('opensubtitles')) {
      return 'FushiPlayer v1';
    }
    return raw!;
  }

  final String apiKey;

  /// The host app's bundled application identity (never a user credential).
  ///
  /// The engine holds no baked secret: the app installs its CI-provided key at
  /// startup (`installBakedOpenSubtitlesKey` in the fushi app, reading the
  /// untracked `opensubtitles_secret.dart`). Hosts that bundle none -- the
  /// headless server, tests -- keep the empty default, which means "no
  /// built-in key". Mutable so isolated client tests can set it.
  static String embeddedApiKey = '';

  /// Keep [apiKey] as the user's override so exports never copy the app key.
  String get effectiveApiKey {
    if (apiKey.trim().isNotEmpty) return apiKey.trim();
    // The bundled credential belongs to OpenSubtitles, not arbitrary mirrors
    // or user-supplied servers. Custom endpoints need their own explicit key.
    final bool officialApi =
        baseUrl.scheme == 'https' &&
        baseUrl.host == 'api.opensubtitles.com' &&
        baseUrl.port == 443 &&
        baseUrl.path.replaceFirst(RegExp(r'/$'), '') == '/api/v1';
    return officialApi ? embeddedApiKey.trim() : '';
  }

  final String? username;
  final String? password;
  final String userAgent;
  final Uri baseUrl;
  final bool enabled;
  final int priority;
  final bool allowInsecureHttp;

  bool get hasLoginCredentials =>
      username?.trim().isNotEmpty == true && password?.isNotEmpty == true;

  Map<String, Object?> toJson({bool includeSecrets = true}) =>
      <String, Object?>{
        if (includeSecrets) 'apiKey': apiKey,
        if (includeSecrets) 'username': username,
        if (includeSecrets) 'password': password,
        'userAgent': userAgent,
        'baseUrl': baseUrl.toString(),
        'enabled': enabled,
        'priority': priority,
        'allowInsecureHttp': allowInsecureHttp,
      };

  @override
  String toString() =>
      'OpenSubtitlesConfig(baseUrlHost=${baseUrl.host}, enabled=$enabled, '
      'priority=$priority, loginConfigured=$hasLoginCredentials)';
}

class OpenSubtitlesSearchRecord {
  const OpenSubtitlesSearchRecord({
    required this.fileId,
    required this.fileName,
    required this.language,
    this.releaseName,
    this.season,
    this.episode,
    this.downloadCount = 0,
    this.hearingImpaired = false,
    this.fps,
    this.uploadedAtMs,
    this.aiTranslated = false,
    this.fromTrusted = false,
    this.work,
  });

  final int fileId;
  final String fileName;
  final String language;
  final String? releaseName;
  final int? season;
  final int? episode;
  final int downloadCount;
  final bool hearingImpaired;
  final double? fps;

  /// `attributes.upload_date`（ISO-8601）→ epoch 毫秒；缺失/不可解析 null。
  final int? uploadedAtMs;

  /// `attributes.ai_translated`：机翻标记（排序降权，UI 明示）。
  final bool aiTranslated;

  /// `attributes.from_trusted`：可信上传者。
  final bool fromTrusted;

  /// `attributes.feature_details` 自述的作品身份（BUG-3068）。moviehash 档会撞车：
  /// 一部电影按哈希搜回过毫不相干的剧集，只有这里的 id / 种类能把它认出来。
  final SubtitleWorkClaim? work;
}

/// `feature_details` → 作品身份。剧集类（`Episode` / `Tvshow`）取**父级**（剧本身）
/// 的标题与 id：目标作品是整部剧，单集 id 与它无从比较。纯函数。
SubtitleWorkClaim? parseOpenSubtitlesFeatureWork(
  Map<Object?, Object?> feature,
) {
  if (feature.isEmpty) return null;
  final String type = (_string(feature['feature_type']) ?? '').toLowerCase();
  final bool series = type == 'episode' || type == 'tvshow';
  final VideoMetadataMediaKind? kind = type == 'movie'
      ? VideoMetadataMediaKind.movie
      : series
      ? VideoMetadataMediaKind.tv
      : null;
  int? positive(Object? raw) {
    final int? value = _int(raw);
    return value == null || value <= 0 ? null : value;
  }

  final int? imdb = positive(
    series ? feature['parent_imdb_id'] : feature['imdb_id'],
  );
  return SubtitleWorkClaim(
    titles: <String?>[
      _string(feature[series ? 'parent_title' : 'title']),
    ].nonNulls,
    year: positive(feature['year']),
    kind: kind,
    tmdbId: positive(series ? feature['parent_tmdb_id'] : feature['tmdb_id']),
    imdbId: imdb == null ? null : 'tt$imdb',
  );
}

List<OpenSubtitlesSearchRecord> parseOpenSubtitlesSearchResponse(String body) =>
    parseOpenSubtitlesSearchPage(body).records;

/// 一页搜索响应：文件级记录 + 服务端自报的分页信息（没报就是 null）。
///
/// [entryCount] 是 `data[]` 的条数（分页按它计；一条字幕可以带多个文件，[records]
/// 的长度与页大小不可比）。
typedef OpenSubtitlesSearchPage = ({
  List<OpenSubtitlesSearchRecord> records,
  int entryCount,
  int? totalPages,
  int? perPage,
});

OpenSubtitlesSearchPage parseOpenSubtitlesSearchPage(String body) {
  final Object? decoded = jsonDecode(body);
  if (decoded is! Map) {
    throw const FormatException('OpenSubtitles response must be an object');
  }
  final Object? rawData = decoded['data'];
  if (rawData is! List) {
    throw const FormatException('OpenSubtitles response data must be an array');
  }
  final List<OpenSubtitlesSearchRecord> records = <OpenSubtitlesSearchRecord>[];
  for (final Object? rawEntry in rawData) {
    if (rawEntry is! Map) continue;
    final Map<Object?, Object?> attributes = rawEntry['attributes'] is Map
        ? rawEntry['attributes']! as Map<Object?, Object?>
        : const <Object?, Object?>{};
    final Object? rawFiles = attributes['files'];
    if (rawFiles is! List) continue;
    final Map<Object?, Object?> feature = attributes['feature_details'] is Map
        ? attributes['feature_details']! as Map<Object?, Object?>
        : const <Object?, Object?>{};
    final String language = _string(attributes['language']) ?? '';
    for (final Object? rawFile in rawFiles) {
      if (rawFile is! Map) continue;
      final int? fileId = _int(rawFile['file_id']);
      final String? fileName = _string(rawFile['file_name']);
      if (fileId == null || fileName == null || fileName.isEmpty) continue;
      records.add(
        OpenSubtitlesSearchRecord(
          fileId: fileId,
          fileName: fileName,
          language: language,
          releaseName: _string(attributes['release']),
          season: _int(feature['season_number']),
          episode: _int(feature['episode_number']),
          downloadCount: _int(attributes['download_count']) ?? 0,
          hearingImpaired: attributes['hearing_impaired'] == true,
          fps: _double(attributes['fps']),
          uploadedAtMs: attributes['upload_date'] is String
              ? DateTime.tryParse(
                  attributes['upload_date']! as String,
                )?.toUtc().millisecondsSinceEpoch
              : null,
          aiTranslated: attributes['ai_translated'] == true,
          fromTrusted: attributes['from_trusted'] == true,
          work: parseOpenSubtitlesFeatureWork(feature),
        ),
      );
    }
  }
  return (
    records: records,
    entryCount: rawData.length,
    totalPages: _int(decoded['total_pages']),
    perPage: _int(decoded['per_page']),
  );
}

class OpenSubtitlesClient implements VideoSubtitleProvider {
  OpenSubtitlesClient({
    required this.config,
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 20),
    bool closesClient = true,
  }) : _client = client ?? createAppHttpIoClient(),
       _closesClient = client == null || closesClient;

  final OpenSubtitlesConfig config;
  final http.Client _client;
  final bool _closesClient;
  final Duration requestTimeout;
  String? _token;
  Uri? _downloadApiBase;

  int? get quotaRemaining => _quotaRemaining;
  int? _quotaRemaining;

  @override
  String get id => 'opensubtitles';

  @override
  int get priority => config.priority;

  Future<void> login() async {
    if (!config.hasLoginCredentials) {
      throw const ExternalProviderFailure(
        providerId: 'opensubtitles',
        operation: 'login',
        kind: ExternalProviderFailureKind.unauthorized,
        message: 'login credentials are not configured',
      );
    }
    final http.Response response = await _client
        .post(
          _apiUri(config.baseUrl, 'login'),
          headers: _headers(includeAuthorization: false, jsonBody: true),
          body: jsonEncode(<String, String>{
            'username': config.username!.trim(),
            'password': config.password!,
          }),
        )
        .timeout(requestTimeout);
    _requireSuccess('login', response);
    final Object? decoded = jsonDecode(response.body);
    if (decoded is! Map || _string(decoded['token']) == null) {
      throw const ExternalProviderFailure(
        providerId: 'opensubtitles',
        operation: 'login',
        kind: ExternalProviderFailureKind.invalidResponse,
        message: 'login response did not include a token',
      );
    }
    _token = _string(decoded['token']);
    final String? rawBase = _string(decoded['base_url']);
    if (rawBase != null) {
      final Uri? candidate = Uri.tryParse(rawBase);
      if (candidate == null || !_isTrustedDownloadApiBase(candidate)) {
        throw const ExternalProviderFailure(
          providerId: 'opensubtitles',
          operation: 'login',
          kind: ExternalProviderFailureKind.invalidResponse,
          message: 'login response included an untrusted API base URL',
        );
      }
      _downloadApiBase = candidate;
    }
  }

  @override
  Future<ProviderBatchResult<VideoSubtitleCandidate>> search(
    VideoSubtitleSearchRequest request,
  ) async {
    if (!config.enabled) {
      return ProviderBatchResult<VideoSubtitleCandidate>.failure(
        const ExternalProviderFailure(
          providerId: 'opensubtitles',
          operation: 'search',
          kind: ExternalProviderFailureKind.unavailable,
          message: 'provider is disabled',
        ),
      );
    }
    if (config.effectiveApiKey.isEmpty) {
      return ProviderBatchResult<VideoSubtitleCandidate>.failure(
        const ExternalProviderFailure(
          providerId: 'opensubtitles',
          operation: 'search',
          kind: ExternalProviderFailureKind.unauthorized,
          message: 'OpenSubtitles API key is not configured',
        ),
      );
    }
    try {
      final List<Map<String, String>> queries = _searchQueries(request);
      if (queries.isEmpty) {
        throw const ExternalProviderFailure(
          providerId: 'opensubtitles',
          operation: 'search',
          kind: ExternalProviderFailureKind.unsupported,
          message: 'a title, external id, or file hash is required',
        );
      }
      if (config.hasLoginCredentials && _token == null) await login();
      for (final Map<String, String> query in queries) {
        final OpenSubtitlesSearchPage page = await _requestSearch(query);
        final List<OpenSubtitlesSearchRecord> records = page.records;
        if (records.isEmpty) continue;
        // 与 SubDL 同一类问题：一页混全部语言、有页大小上限，用户想要的语言可能被
        // 挤出第一页。没有硬语言过滤、且命中的这一页没装下全部条目时，再按想要的
        // 语言补查一轮（页没截断时补查拿不到新条目）；补查失败不吞——带着结果一起
        // 报出去，面板说「没查全」而不是「没有该语言」。
        final List<String> preferred = request.languages.isEmpty
            ? normalizeOpenSubtitlesLanguages(request.preferredLanguages)
            : const <String>[];
        final Map<int, OpenSubtitlesSearchRecord> merged =
            <int, OpenSubtitlesSearchRecord>{
              for (final OpenSubtitlesSearchRecord r in records) r.fileId: r,
            };
        final List<ExternalProviderFailure> failures =
            <ExternalProviderFailure>[];
        if (preferred.isNotEmpty &&
            isSubtitleSearchPageTruncated(
              returned: page.entryCount,
              page: request.page,
              totalPages: page.totalPages,
              pageSize: page.perPage,
            )) {
          try {
            for (final OpenSubtitlesSearchRecord r in (await _requestSearch(
              <String, String>{...query, 'languages': preferred.join(',')},
            )).records) {
              merged.putIfAbsent(r.fileId, () => r);
            }
          } on Object catch (error) {
            failures.add(
              ExternalProviderFailure.fromException(
                providerId: id,
                operation: 'search',
                error: error,
              ),
            );
          }
        }
        return ProviderBatchResult<VideoSubtitleCandidate>(
          items: merged.values.map(
            (OpenSubtitlesSearchRecord record) =>
                _OpenSubtitlesCandidate(record, priority),
          ),
          failures: failures,
          successfulProviderCount: 1,
        );
      }
      return ProviderBatchResult<VideoSubtitleCandidate>.success(
        const <VideoSubtitleCandidate>[],
      );
    } on Object catch (error) {
      return ProviderBatchResult<VideoSubtitleCandidate>.failure(
        ExternalProviderFailure.fromException(
          providerId: id,
          operation: 'search',
          error: error,
        ),
      );
    }
  }

  @override
  /// OpenSubtitles 的 `/download` 就是计配额的那一步（响应带 `remaining`），
  /// 绝不为一个展示标签消耗用户的每日额度。
  @override
  bool get allowsFreeProbeDownload => false;

  @override
  Future<VideoSubtitleDownload> download(
    VideoSubtitleCandidate candidate,
  ) async {
    if (!config.enabled || config.effectiveApiKey.isEmpty) {
      throw const ExternalProviderFailure(
        providerId: 'opensubtitles',
        operation: 'download',
        kind: ExternalProviderFailureKind.unavailable,
        message: 'provider is not configured',
      );
    }
    if (candidate is! _OpenSubtitlesCandidate) {
      throw const ExternalProviderFailure(
        providerId: 'opensubtitles',
        operation: 'download',
        kind: ExternalProviderFailureKind.unsupported,
        message: 'candidate belongs to another provider',
      );
    }
    try {
      if (config.hasLoginCredentials && _token == null) await login();
      http.Response response = await _requestDownloadLink(
        candidate.record.fileId,
      );
      if (response.statusCode == 401 && config.hasLoginCredentials) {
        _token = null;
        await login();
        response = await _requestDownloadLink(candidate.record.fileId);
      }
      _requireSuccess('download-link', response);
      final Object? decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        throw const FormatException('download link response must be an object');
      }
      _quotaRemaining = _int(decoded['remaining']) ?? _quotaRemaining;
      final Uri? temporaryLink = Uri.tryParse(_string(decoded['link']) ?? '');
      if (temporaryLink == null || !_isSafeTemporaryLink(temporaryLink)) {
        throw const ExternalProviderFailure(
          providerId: 'opensubtitles',
          operation: 'download-link',
          kind: ExternalProviderFailureKind.invalidResponse,
          message: 'provider returned an invalid temporary download link',
        );
      }
      final Uint8List subtitleBytes = await _downloadTemporaryFile(
        temporaryLink,
      );
      final String fileName =
          _string(decoded['file_name']) ?? candidate.record.fileName;
      return VideoSubtitleDownload(
        bytes: subtitleBytes,
        fileName: fileName,
        language: candidate.language,
      );
    } on Object catch (error) {
      throw ExternalProviderFailure.fromException(
        providerId: id,
        operation: 'download',
        error: error,
      );
    }
  }

  Future<Uint8List> _downloadTemporaryFile(Uri initialUri) async {
    Uri current = initialUri.replace(fragment: '');
    final Set<String> visited = <String>{};
    for (int redirectCount = 0; redirectCount <= 5; redirectCount++) {
      if (!_isSafeTemporaryLink(current) || !visited.add(current.toString())) {
        throw const ExternalProviderFailure(
          providerId: 'opensubtitles',
          operation: 'download-file',
          kind: ExternalProviderFailureKind.invalidResponse,
          message: 'subtitle download redirect was unsafe',
        );
      }
      // Temporary-link requests deliberately carry no OpenSubtitles API key,
      // bearer token, cookie, or referrer. A cross-origin redirect therefore
      // cannot inherit credentials from an authenticated API request.
      final http.Request request = http.Request('GET', current)
        ..followRedirects = false
        ..maxRedirects = 0;
      final http.StreamedResponse response = await _client
          .send(request)
          .timeout(requestTimeout);
      if (_isRedirectStatus(response.statusCode)) {
        final String? rawLocation = response.headers['location'];
        await _cancelStream(response.stream);
        if (redirectCount == 5 || rawLocation == null) {
          throw const ExternalProviderFailure(
            providerId: 'opensubtitles',
            operation: 'download-file',
            kind: ExternalProviderFailureKind.invalidResponse,
            message: 'subtitle download redirect was invalid',
          );
        }
        final Uri? location = Uri.tryParse(rawLocation);
        final Uri? next = location == null
            ? null
            : current.resolveUri(location).replace(fragment: '');
        if (next == null || !_isSafeTemporaryLink(next)) {
          throw const ExternalProviderFailure(
            providerId: 'opensubtitles',
            operation: 'download-file',
            kind: ExternalProviderFailureKind.invalidResponse,
            message: 'subtitle download redirect was unsafe',
          );
        }
        current = next;
        continue;
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await _cancelStream(response.stream);
        _requireSuccess(
          'download-file',
          http.Response('', response.statusCode, headers: response.headers),
        );
      }
      if ((response.contentLength ?? 0) > kMaximumSubtitleDownloadBytes) {
        await _cancelStream(response.stream);
        throw const ExternalProviderFailure(
          providerId: 'opensubtitles',
          operation: 'download-file',
          kind: ExternalProviderFailureKind.invalidResponse,
          message: 'subtitle download exceeded the size limit',
        );
      }
      return _readLimitedSubtitleBody(response.stream.timeout(requestTimeout));
    }
    throw StateError('unreachable OpenSubtitles redirect loop');
  }

  Future<Uint8List> _readLimitedSubtitleBody(Stream<List<int>> stream) async {
    final BytesBuilder body = BytesBuilder(copy: false);
    int length = 0;
    await for (final List<int> chunk in stream) {
      length += chunk.length;
      if (length > kMaximumSubtitleDownloadBytes) {
        throw const ExternalProviderFailure(
          providerId: 'opensubtitles',
          operation: 'download-file',
          kind: ExternalProviderFailureKind.invalidResponse,
          message: 'subtitle download exceeded the size limit',
        );
      }
      body.add(chunk);
    }
    return body.takeBytes();
  }

  Future<void> _cancelStream(Stream<List<int>> stream) async {
    final StreamSubscription<List<int>> subscription = stream.listen(
      (_) {},
      onError: (_) {},
    );
    await subscription.cancel();
  }

  Future<http.Response> _requestDownloadLink(int fileId) => _client
      .post(
        _apiUri(_downloadApiBase ?? config.baseUrl, 'download'),
        headers: _headers(jsonBody: true),
        body: jsonEncode(<String, int>{'file_id': fileId}),
      )
      .timeout(requestTimeout);

  Future<OpenSubtitlesSearchPage> _requestSearch(
    Map<String, String> query,
  ) async {
    http.Response response = await _client
        .get(
          _apiUri(config.baseUrl, 'subtitles').replace(queryParameters: query),
          headers: _headers(),
        )
        .timeout(requestTimeout);
    if (response.statusCode == 401 && config.hasLoginCredentials) {
      _token = null;
      await login();
      response = await _client
          .get(
            _apiUri(
              config.baseUrl,
              'subtitles',
            ).replace(queryParameters: query),
            headers: _headers(),
          )
          .timeout(requestTimeout);
    }
    // A failed precise lookup is not evidence that a broader query is safe.
    // In particular, authentication, rate-limit and quota failures must be
    // surfaced exactly and may never be hidden by a title fallback.
    _requireSuccess('search', response);
    return parseOpenSubtitlesSearchPage(utf8.decode(response.bodyBytes));
  }

  List<Map<String, String>> _searchQueries(VideoSubtitleSearchRequest request) {
    final VideoMediaReference? media = request.media;
    final LocalVideoFingerprint? fingerprint = request.fingerprint;
    final String? imdb = media?.imdbId?.replaceFirst(
      RegExp(r'^tt', caseSensitive: false),
      '',
    );
    // 归一后再发：Fushi 内部是大类码，OpenSubtitles 要 BCP-47（BUG-1846）。
    final List<String> languages = normalizeOpenSubtitlesLanguages(
      request.languages,
    );
    final Map<String, String> common = <String, String>{
      'page': '${request.page}',
      if (languages.isNotEmpty) 'languages': languages.join(','),
    };
    final Map<String, String> episode = <String, String>{
      if (request.effectiveSeason != null)
        'season_number': '${request.effectiveSeason}',
      if (request.effectiveEpisode != null)
        'episode_number': '${request.effectiveEpisode}',
    };
    final List<Map<String, String>> queries = <Map<String, String>>[];

    // OpenSubtitles' file hash is only well-defined together with the byte
    // size. Never mix it with IDs or titles: an empty result advances to the
    // next identity tier in a separate request.
    if (fingerprint?.openSubtitlesMovieHash?.trim().isNotEmpty == true &&
        fingerprint!.fileSize > 0) {
      queries.add(<String, String>{
        ...common,
        'moviehash': fingerprint.openSubtitlesMovieHash!.trim(),
        'moviebytesize': '${fingerprint.fileSize}',
      });
    }
    if (imdb?.trim().isNotEmpty == true && media != null) {
      queries.add(<String, String>{
        ...common,
        if (media.mediaKind == VideoMetadataMediaKind.movie)
          'imdb_id': imdb!.trim()
        else
          'parent_imdb_id': imdb!.trim(),
        ...episode,
      });
    }
    if (media?.tmdbId != null) {
      queries.add(<String, String>{
        ...common,
        if (media!.mediaKind == VideoMetadataMediaKind.movie)
          'tmdb_id': '${media.tmdbId}'
        else
          'parent_tmdb_id': '${media.tmdbId}',
        ...episode,
      });
    }
    if (request.effectiveQuery.isNotEmpty) {
      queries.add(<String, String>{
        ...common,
        'query': request.effectiveQuery,
        if (media?.year != null && media!.year! > 0) 'year': '${media.year}',
        ...episode,
      });
    }
    return queries;
  }

  Map<String, String> _headers({
    bool includeAuthorization = true,
    bool jsonBody = false,
  }) => <String, String>{
    'Api-Key': config.effectiveApiKey,
    'User-Agent': config.userAgent,
    'Accept': 'application/json',
    if (jsonBody) 'Content-Type': 'application/json',
    if (includeAuthorization && _token != null)
      'Authorization': 'Bearer $_token',
  };

  void _requireSuccess(String operation, http.Response response) {
    if (response.statusCode >= 200 && response.statusCode < 300) return;
    final int status = response.statusCode;
    final int? remaining = _responseRemaining(response);
    _quotaRemaining = remaining ?? _quotaRemaining;
    throw ExternalProviderFailure(
      providerId: 'opensubtitles',
      operation: operation,
      kind: switch (status) {
        401 => ExternalProviderFailureKind.unauthorized,
        403 => ExternalProviderFailureKind.forbidden,
        406 => ExternalProviderFailureKind.quotaExceeded,
        429 when remaining == 0 => ExternalProviderFailureKind.quotaExceeded,
        429 => ExternalProviderFailureKind.rateLimited,
        404 => ExternalProviderFailureKind.notFound,
        _ => ExternalProviderFailureKind.unavailable,
      },
      message: switch (status) {
        401 => 'OpenSubtitles authorization failed',
        406 => 'OpenSubtitles download quota was exhausted',
        429 => 'OpenSubtitles request limit was reached',
        _ => 'OpenSubtitles returned HTTP $status',
      },
      statusCode: status,
      quotaRemaining: remaining,
      retryAfter: _retryAfter(response.headers['retry-after']),
      retryable: status == 429 || status >= 500,
    );
  }

  bool _isTrustedDownloadApiBase(Uri candidate) {
    if (candidate.scheme != 'https' &&
        !(candidate.scheme == 'http' &&
            (config.allowInsecureHttp || _isLoopback(candidate.host)))) {
      return false;
    }
    if (candidate.host == config.baseUrl.host) return true;
    return candidate.host.toLowerCase().endsWith('.opensubtitles.com');
  }

  bool _isSafeTemporaryLink(Uri candidate) {
    if (candidate.userInfo.isNotEmpty) return false;
    if (candidate.scheme == 'https') return candidate.host.isNotEmpty;
    return candidate.scheme == 'http' &&
        candidate.host.isNotEmpty &&
        _isLoopback(candidate.host);
  }

  @override
  void close() {
    if (_closesClient) _client.close();
  }
}

class _OpenSubtitlesCandidate extends VideoSubtitleCandidate {
  _OpenSubtitlesCandidate(this.record, int providerPriority)
    : super(
        providerId: 'opensubtitles',
        remoteId: '${record.fileId}',
        fileName: record.fileName,
        language: record.language,
        providerPriority: providerPriority,
        releaseName: record.releaseName,
        season: record.season,
        episode: record.episode,
        downloadCount: record.downloadCount,
        hearingImpaired: record.hearingImpaired,
        work: record.work,
        fps: record.fps,
        uploadedAtMs: record.uploadedAtMs,
        aiTranslated: record.aiTranslated,
        fromTrusted: record.fromTrusted,
      );

  final OpenSubtitlesSearchRecord record;
}

Uri _apiUri(Uri base, String operation) {
  final String prefix = base.path.endsWith('/')
      ? base.path.substring(0, base.path.length - 1)
      : base.path;
  return base.replace(path: '$prefix/$operation', query: '');
}

String? _string(Object? value) => value is String ? value : null;

int? _int(Object? value) => value is int
    ? value
    : value is num
    ? value.toInt()
    : int.tryParse(value?.toString() ?? '');

double? _double(Object? value) =>
    value is num ? value.toDouble() : double.tryParse(value?.toString() ?? '');

int? _responseRemaining(http.Response response) {
  final int? header = int.tryParse(
    response.headers['ratelimit-remaining'] ??
        response.headers['x-ratelimit-remaining'] ??
        '',
  );
  if (header != null) return header;
  try {
    final Object? decoded = jsonDecode(response.body);
    return decoded is Map ? _int(decoded['remaining']) : null;
  } on FormatException {
    return null;
  }
}

Duration? _retryAfter(String? raw) {
  final int? seconds = int.tryParse(raw?.trim() ?? '');
  return seconds == null || seconds < 0 ? null : Duration(seconds: seconds);
}

bool _isLoopback(String host) {
  final String normalized = host.toLowerCase();
  if (normalized == 'localhost' || normalized == '::1') return true;
  final List<String> parts = normalized.split('.');
  return parts.length == 4 && parts.first == '127';
}

bool _isRedirectStatus(int statusCode) =>
    statusCode == 301 ||
    statusCode == 302 ||
    statusCode == 303 ||
    statusCode == 307 ||
    statusCode == 308;
