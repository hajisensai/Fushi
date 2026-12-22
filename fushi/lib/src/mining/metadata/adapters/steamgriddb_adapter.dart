/// SteamGridDB（`https://www.steamgriddb.com`）：社区制作的游戏封面与横幅，按名字认条目。
/// 只给名字和图，没有简介 / 日期 / 开发商。协议见 https://www.steamgriddb.com/api/v2
/// （OpenAPI：`/static/openapi.yml`）。
///
/// 需要用户自备 API key。没配好时 [isEnabled] 为 false，任何方法都不发请求。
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

class SteamGridDbMetadataAdapter implements CredentialedGalgameMetadataAdapter {
  SteamGridDbMetadataAdapter({
    http.Client? client,
    GalgameRateLimiter? rateLimiter,
    String? Function()? apiKey,
  }) : _client = client ?? createAppHttpIoClient(),
       _ownsClient = client == null,
       _gate = rateLimiter ?? _sharedGate,
       _apiKey =
           apiKey ?? (() => GalgameSourceCredentials.current.steamGridDbApiKey);

  final http.Client _client;
  final bool _ownsClient;
  final GalgameRateLimiter _gate;
  final String? Function() _apiKey;

  /// 文档没有写限额，用全站默认节奏。
  static final GalgameRateLimiter _sharedGate = GalgameRateLimiter();

  static const String _host = 'www.steamgriddb.com';

  /// 竖版封面的三个官方尺寸（其余是横版 / 方形）。
  static const String _coverDimensions = '600x900,342x482,660x930';

  @override
  GalgameMetadataSource get source => GalgameMetadataSource.steamgriddb;

  @override
  bool get isEnabled => _apiKey() != null;

  // 纯数字属于 Bangumi，带前缀消歧。
  @override
  bool validateId(String id) =>
      RegExp(r'^sgdb[1-9][0-9]{0,15}$').hasMatch(id.trim());

  @override
  String? externalUrl(String id) =>
      validateId(id) ? 'https://$_host/game/${id.trim().substring(4)}' : null;

  @override
  Future<List<SourceCandidate>> searchByName(
    String name, {
    int limit = 10,
  }) async {
    final String term = name.trim();
    // 词是地址里的一段：只有点的词会被当成相对路径吃掉。
    if (term.isEmpty || limit <= 0 || RegExp(r'^\.+$').hasMatch(term)) {
      return const <SourceCandidate>[];
    }
    final Object? games = await _get(<String>['search', 'autocomplete', term]);
    if (games == null) {
      return const <SourceCandidate>[];
    }
    if (games is! List<Object?>) {
      throw GalgameMetadataException(
        'Invalid SteamGridDB game list',
        source: source,
      );
    }
    return <SourceCandidate>[
      for (final _Record game in games.whereType<_Record>().take(limit))
        SourceCandidate(
          source: source,
          externalId: _idOf(game),
          name: draftString(game['name']),
        ),
    ];
  }

  @override
  Future<GalgameMetadataDraft?> fetchById(String id) async {
    if (!validateId(id)) {
      throw GalgameMetadataException(
        'Invalid SteamGridDB game ID',
        source: source,
      );
    }
    final String externalId = id.trim();
    final String number = externalId.substring(4);
    final Object? game = await _get(<String>['games', 'id', number]);
    if (game == null) {
      return null;
    }
    if (game is! _Record || _idOf(game) != externalId) {
      throw GalgameMetadataException(
        'Unexpected SteamGridDB game',
        source: source,
      );
    }
    return GalgameMetadataDraft(
      externalId: externalId,
      name: draftString(game['name']),
      coverUrl: await _topImage('grids', number, <String, String>{
        'dimensions': _coverDimensions,
      }),
      backdropUrl: await _topImage('heroes', number, const <String, String>{}),
    );
  }

  String _idOf(_Record game) {
    final String id = 'sgdb${game['id']}';
    if (!validateId(id)) {
      throw GalgameMetadataException(
        'Missing SteamGridDB game ID',
        source: source,
      );
    }
    return id;
  }

  /// 该类图的第一张：只要静态图，成人图与恶搞图不要。没有图返回 null。
  Future<String?> _topImage(
    String kind,
    String number,
    Map<String, String> query,
  ) async {
    final Object? images = await _get(
      <String>[kind, 'game', number],
      <String, String>{
        ...query,
        'types': 'static',
        'nsfw': 'false',
        'humor': 'false',
        'limit': '1',
      },
    );
    if (images is! List<Object?>) return null;
    for (final _Record image in images.whereType<_Record>()) {
      final Uri? url = Uri.tryParse(draftString(image['url']) ?? '');
      if (url != null && url.scheme == 'https' && url.host.isNotEmpty) {
        return url.toString();
      }
    }
    return null;
  }

  /// 取信封里的 `data`；404 = 没有这一条，返回 null。
  Future<Object?> _get(
    List<String> path, [
    Map<String, String> query = const <String, String>{},
  ]) => _gate.run(() async {
    final String? key = _apiKey();
    if (key == null) {
      throw GalgameMetadataException(
        'SteamGridDB is not configured',
        source: source,
      );
    }
    final http.Response response = await sendGalgameMetadataRequest(
      source,
      () => _client.get(
        Uri(
          scheme: 'https',
          host: _host,
          pathSegments: <String>['api', 'v2', ...path],
          queryParameters: query.isEmpty ? null : query,
        ),
        headers: <String, String>{
          'Accept': 'application/json',
          'User-Agent': kGalgameMetadataUserAgent,
          'Authorization': 'Bearer $key',
        },
      ),
    );
    _gate.noteResponse(response.statusCode, response.headers);
    if (response.statusCode == 404) {
      return null;
    }
    final Object? decoded = decodeGalgameMetadataResponse(source, response);
    if (decoded is! _Record || decoded['success'] != true) {
      throw GalgameMetadataException(
        'Invalid SteamGridDB response',
        source: source,
      );
    }
    return decoded['data'];
  });

  @override
  void close() {
    if (_ownsClient) _client.close();
  }
}
