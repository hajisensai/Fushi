/// IGDB（`https://www.igdb.com`）：主流商业游戏资料。协议见 https://api-docs.igdb.com 。
///
/// 需要用户自备 Twitch 应用凭据：先用 client credentials 换 app access token
/// （https://dev.twitch.tv/docs/authentication/getting-tokens-oauth/ ），再带
/// `Client-ID` + `Authorization: Bearer` 请求 `https://api.igdb.com/v4/games`。token 只留在
/// 内存里。凭据没配好时 [isEnabled] 为 false，任何方法都不发请求。
library;

import 'package:fushi/src/mining/metadata/galgame_metadata_adapter.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_draft.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_http.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_rate_limit.dart';
import 'package:fushi/src/mining/metadata/galgame_source_credentials.dart';
import 'package:fushi_engine/mining/metadata/galgame_metadata_source.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:http/http.dart' as http;

typedef _Record = Map<String, Object?>;

class IgdbMetadataAdapter implements CredentialedGalgameMetadataAdapter {
  IgdbMetadataAdapter({
    http.Client? client,
    GalgameRateLimiter? rateLimiter,
    IgdbAppCredentials? Function()? credentials,
    DateTime Function() now = DateTime.now,
  }) : _client = client ?? createAppHttpIoClient(),
       _ownsClient = client == null,
       _gate = rateLimiter ?? _sharedGate,
       _credentials =
           credentials ??
           (() => GalgameSourceCredentials.current.igdbCredentials),
       _now = now;

  final http.Client _client;
  final bool _ownsClient;
  final GalgameRateLimiter _gate;
  final IgdbAppCredentials? Function() _credentials;
  final DateTime Function() _now;

  /// 官方上限每秒 4 次。
  static final GalgameRateLimiter _sharedGate = GalgameRateLimiter(
    capacity: 1,
    refillInterval: const Duration(milliseconds: 260),
  );

  static final Uri _tokenUri = Uri.https('id.twitch.tv', '/oauth2/token');
  static final Uri _gamesUri = Uri.https('api.igdb.com', '/v4/games');

  /// 「Erotic」主题的固定 id（官方文档「Removing erotic games」一节）。
  static const int _eroticThemeId = 42;

  /// 发行日期格式 `YYYYMMMMDD`（完整到日）的 id。
  static const int _fullDateFormat = 0;

  static const String _candidateFields =
      'name,summary,first_release_date,'
      'release_dates.date,release_dates.date_format,cover.image_id';
  static const String _detailFields =
      '$_candidateFields,url,total_rating,'
      'artworks.image_id,artworks.width,artworks.height,artworks.animated,'
      'artworks.alpha_channel,alternative_names.name,game_localizations.name,'
      'genres.name,themes.name,involved_companies.developer,'
      'involved_companies.company.name';

  ({IgdbAppCredentials credentials, String value, DateTime expiresAt})? _token;

  @override
  GalgameMetadataSource get source => GalgameMetadataSource.igdb;

  @override
  bool get isEnabled => _credentials() != null;

  // 纯数字属于 Bangumi，带前缀消歧。
  @override
  bool validateId(String id) =>
      RegExp(r'^igdb[1-9][0-9]{0,15}$').hasMatch(id.trim());

  /// 条目页按 slug 寻址，从数字 ID 推不出来；真实地址随详情存进
  /// [GalgameMetadataDraft.pageUrl]。
  @override
  String? externalUrl(String id) => null;

  @override
  Future<List<SourceCandidate>> searchByName(
    String name, {
    int limit = 10,
  }) async {
    // 查询语言里字符串用双引号括起；文档没有给转义规则，引号 / 反斜杠 / 控制字符一律换成
    // 空格，名字里的内容不可能跳出字符串变成语句。
    final String term = name
        .replaceAll(RegExp(r'["\\\x00-\x1f\x7f]'), ' ')
        .trim();
    if (term.isEmpty || limit <= 0) {
      return const <SourceCandidate>[];
    }
    final List<_Record> games = await _query(
      'search "$term"; fields $_candidateFields; '
      'limit ${limit.clamp(1, 500)};',
    );
    return <SourceCandidate>[
      for (final _Record game in games.take(limit))
        SourceCandidate(
          source: source,
          externalId: _idOf(game),
          name: draftString(game['name']),
          coverUrl: _imageUrl(game['cover'], 'cover_big'),
          releaseDate: _releaseDate(game),
          summary: summaryExcerpt(game['summary']),
        ),
    ];
  }

  @override
  Future<GalgameMetadataDraft?> fetchById(String id) async {
    if (!validateId(id)) {
      throw GalgameMetadataException('Invalid IGDB game ID', source: source);
    }
    final String externalId = id.trim();
    final List<_Record> games = await _query(
      'fields $_detailFields; where id = ${externalId.substring(4)}; limit 1;',
    );
    if (games.isEmpty) {
      return null;
    }
    final _Record game = games.first;
    if (_idOf(game) != externalId) {
      throw GalgameMetadataException('Unexpected IGDB game', source: source);
    }
    final String? name = draftString(game['name']);
    final List<String> otherTitles = draftStringList(<Object?>[
      for (final _Record r in _rows(game['alternative_names'])) r['name'],
      for (final _Record r in _rows(game['game_localizations'])) r['name'],
    ]).where((String title) => title != name).toList(growable: false);
    final List<String> developers = draftStringList(<Object?>[
      for (final _Record r in _rows(game['involved_companies']))
        if (r['developer'] == true)
          if (r['company'] case final _Record company) company['name'],
    ]);
    final List<_Record> themes = _rows(game['themes']);
    final double? rating = draftDouble(game['total_rating']);
    final Uri? page = Uri.tryParse(draftString(game['url']) ?? '');
    return GalgameMetadataDraft(
      externalId: externalId,
      name: name,
      aliases: otherTitles,
      allTitles: draftStringList(<Object?>[name, ...otherTitles]),
      summary: draftString(game['summary']),
      tags: draftStringList(<Object?>[
        for (final _Record r in _rows(game['genres'])) r['name'],
        for (final _Record r in themes) r['name'],
      ]),
      developer: developers.isEmpty ? null : developers.join(', '),
      releaseDate: _releaseDate(game),
      score: rating == null ? null : rating / 10,
      // 没标这个主题不等于全年龄：资料可能没填全，留 null 让别的源说了算。
      nsfw: themes.any((_Record r) => r['id'] == _eroticThemeId) ? true : null,
      // 264x374 的 2 倍图。
      coverUrl: _imageUrl(game['cover'], 'cover_big_2x'),
      backdropUrl: _backdrop(game),
      pageUrl:
          page != null &&
              page.scheme == 'https' &&
              (page.host == 'igdb.com' || page.host == 'www.igdb.com')
          ? page.toString()
          : null,
    );
  }

  static List<_Record> _rows(Object? value) => value is List<Object?>
      ? value.whereType<_Record>().toList(growable: false)
      : const <_Record>[];

  String _idOf(_Record game) {
    final String id = 'igdb${game['id']}';
    if (!validateId(id)) {
      throw GalgameMetadataException('Missing IGDB game ID', source: source);
    }
    return id;
  }

  /// 首发日期。只知道年 / 季 / 月的条目，接口仍给一个补齐到日的时间戳，所以要靠同一天的
  /// 发行记录确认精度到日，否则不落（[GalgameMetadataDraft.releaseDate] 的约定）。
  static String? _releaseDate(_Record game) {
    final Object? seconds = game['first_release_date'];
    if (seconds is! int ||
        !_rows(game['release_dates']).any(
          (_Record r) =>
              r['date'] == seconds && r['date_format'] == _fullDateFormat,
        )) {
      return null;
    }
    return draftDate(
      DateTime.fromMillisecondsSinceEpoch(
        seconds * 1000,
        isUtc: true,
      ).toIso8601String().split('T').first,
    );
  }

  /// 横版宣传图；带透明通道的多是 logo，动图不能当背景。实机截图不用（与 VNDB 同一口径）。
  static String? _backdrop(_Record game) {
    for (final _Record art in _rows(game['artworks'])) {
      final Object? width = art['width'];
      final Object? height = art['height'];
      if (width is int &&
          height is int &&
          width > height &&
          art['alpha_channel'] != true &&
          art['animated'] != true) {
        final String? url = _imageUrl(art, '1080p');
        if (url != null) return url;
      }
    }
    return null;
  }

  static String? _imageUrl(Object? image, String size) {
    final String? id = image is _Record ? draftString(image['image_id']) : null;
    return id != null && RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)
        ? 'https://images.igdb.com/igdb/image/upload/t_$size/$id.jpg'
        : null;
  }

  Future<List<_Record>> _query(String body) => _gate.run(() async {
    final IgdbAppCredentials? credentials = _credentials();
    if (credentials == null) {
      throw GalgameMetadataException('IGDB is not configured', source: source);
    }
    http.Response response = await _post(credentials, body);
    if (response.statusCode == 401) {
      // token 可能提前失效（官方：401 即重新取 token）。换一个新的再问一次；还是 401 就是
      // 凭据本身被拒。
      _token = null;
      response = await _post(credentials, body);
    }
    _gate.noteResponse(response.statusCode, response.headers);
    final Object? decoded = decodeGalgameMetadataResponse(source, response);
    if (decoded is! List<Object?>) {
      throw GalgameMetadataException('Invalid IGDB response', source: source);
    }
    return _rows(decoded);
  });

  Future<http.Response> _post(
    IgdbAppCredentials credentials,
    String body,
  ) async {
    final String token = await _accessToken(credentials);
    return sendGalgameMetadataRequest(
      source,
      () => _client.post(
        _gamesUri,
        headers: <String, String>{
          'Accept': 'application/json',
          'User-Agent': kGalgameMetadataUserAgent,
          'Client-ID': credentials.clientId,
          'Authorization': 'Bearer $token',
        },
        body: body,
      ),
    );
  }

  Future<String> _accessToken(IgdbAppCredentials credentials) async {
    final ({IgdbAppCredentials credentials, String value, DateTime expiresAt})?
    cached = _token;
    if (cached != null &&
        cached.credentials == credentials &&
        _now().isBefore(cached.expiresAt)) {
      return cached.value;
    }
    // 参数放表单体：Twitch 文档就是这种写法，密钥也不会进请求地址。
    final http.Response response = await sendGalgameMetadataRequest(
      source,
      () => _client.post(
        _tokenUri,
        headers: const <String, String>{
          'Accept': 'application/json',
          'User-Agent': kGalgameMetadataUserAgent,
        },
        body: <String, String>{
          'client_id': credentials.clientId,
          'client_secret': credentials.clientSecret,
          'grant_type': 'client_credentials',
        },
      ),
    );
    final Object? decoded = decodeGalgameMetadataResponse(source, response);
    final String? value = decoded is _Record
        ? draftString(decoded['access_token'])
        : null;
    final int? seconds = decoded is _Record
        ? draftInt(decoded['expires_in'])
        : null;
    if (value == null || seconds == null) {
      throw GalgameMetadataException('Invalid Twitch token', source: source);
    }
    // 提前一分钟换，免得请求在路上过期。
    _token = (
      credentials: credentials,
      value: value,
      expiresAt: _now().add(Duration(seconds: seconds - 60)),
    );
    return value;
  }

  @override
  void close() {
    if (_ownsClient) _client.close();
  }
}
