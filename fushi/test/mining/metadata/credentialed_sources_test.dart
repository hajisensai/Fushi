import 'dart:convert';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/mining/galgame_scrape_controller.dart';
import 'package:fushi/src/mining/galgame_scrape_dialog.dart';
import 'package:fushi/src/mining/metadata/adapters/igdb_adapter.dart';
import 'package:fushi/src/mining/metadata/adapters/steamgriddb_adapter.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_adapter.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_draft.dart';
import 'package:fushi/src/mining/metadata/galgame_metadata_rate_limit.dart';
import 'package:fushi/src/mining/metadata/galgame_source_credentials.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_settings_values.dart';
import 'package:fushi/src/sync/pref_redaction_policy.dart';
import 'package:fushi/src/sync/settings_sync.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/mining/metadata/galgame_metadata_source.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// IGDB / SteamGridDB：接口形状按官方文档造的假响应（没有真实凭据，未实测线上接口）。

const IgdbAppCredentials _app = IgdbAppCredentials(
  clientId: 'CLIENT-ID',
  clientSecret: 'CLIENT-SECRET',
);
const String _key = 'SGDB-KEY';

/// 2020-06-18 / 2020-12-31（只知道年份时接口补齐到年末）。
const int _june18 = 1592438400;
const int _yearEnd = 1609372800;

Map<String, Object?> _game({int releaseDate = _june18, int dateFormat = 0}) =>
    <String, Object?>{
      'id': 1942,
      'name': 'ATRI',
      'summary': 'A robot girl.',
      'url': 'https://www.igdb.com/games/atri',
      'total_rating': 82.5,
      'first_release_date': releaseDate,
      'release_dates': <Object?>[
        <String, Object?>{'date': releaseDate, 'date_format': dateFormat},
      ],
      'cover': <String, Object?>{'id': 1, 'image_id': 'co1abc'},
      'artworks': <Object?>[
        <String, Object?>{
          'image_id': 'logo1',
          'width': 1920,
          'height': 1080,
          'alpha_channel': true,
        },
        <String, Object?>{'image_id': 'tall1', 'width': 600, 'height': 900},
        <String, Object?>{'image_id': 'ar2xyz', 'width': 1920, 'height': 1080},
      ],
      'alternative_names': <Object?>[
        <String, Object?>{'name': 'アトリ'},
        <String, Object?>{'name': 'ATRI'},
      ],
      'genres': <Object?>[
        <String, Object?>{'id': 34, 'name': 'Visual Novel'},
      ],
      'themes': <Object?>[
        <String, Object?>{'id': 18, 'name': 'Science fiction'},
      ],
      'involved_companies': <Object?>[
        <String, Object?>{
          'developer': true,
          'company': <String, Object?>{'name': 'Frontwing'},
        },
        <String, Object?>{
          'developer': false,
          'company': <String, Object?>{'name': 'Publisher'},
        },
      ],
    };

http.Response _json(Object? body, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(body)), status);

http.Response _token([String value = 'TOKEN']) => _json(<String, Object?>{
  'access_token': value,
  'expires_in': 5000,
  'token_type': 'bearer',
});

typedef _Handler = http.Response Function(http.Request request);

MockClient _client(_Handler handler, [List<http.Request>? log]) {
  final MockClient client = MockClient((http.Request request) async {
    log?.add(request);
    return handler(request);
  });
  addTearDown(client.close);
  return client;
}

GalgameRateLimiter _gate() => GalgameRateLimiter(capacity: 50);

IgdbMetadataAdapter _igdb(
  _Handler handler, {
  List<http.Request>? log,
  IgdbAppCredentials? Function()? credentials,
  DateTime Function()? now,
}) => IgdbMetadataAdapter(
  client: _client(handler, log),
  rateLimiter: _gate(),
  credentials: credentials ?? () => _app,
  now: now ?? DateTime.now,
);

SteamGridDbMetadataAdapter _sgdb(
  _Handler handler, {
  List<http.Request>? log,
  String? Function()? apiKey,
}) => SteamGridDbMetadataAdapter(
  client: _client(handler, log),
  rateLimiter: _gate(),
  apiKey: apiKey ?? () => _key,
);

bool _isToken(http.Request request) => request.url.host == 'id.twitch.tv';

class _FreeSource extends GalgameMetadataAdapter {
  final List<String> asked = <String>[];

  @override
  GalgameMetadataSource get source => GalgameMetadataSource.vndb;

  @override
  bool validateId(String id) => false;

  @override
  String? externalUrl(String id) => null;

  @override
  Future<GalgameMetadataDraft?> fetchById(String id) async => null;

  @override
  Future<List<SourceCandidate>> searchByName(
    String name, {
    int limit = 10,
  }) async {
    asked.add(name);
    return const <SourceCandidate>[];
  }
}

void main() {
  group('未配置不发请求', () {
    test('搜索只问已启用的源，游戏名不发给没配置的源；点名它时明说没配置', () async {
      final List<http.Request> sent = <http.Request>[];
      final _FreeSource free = _FreeSource();
      final GalgameScrapeController controller = GalgameScrapeController(
        adapters: <GalgameMetadataAdapter>[
          free,
          _igdb((_) => _json(<Object?>[]), log: sent, credentials: () => null),
          _sgdb((_) => _json(<Object?>[]), log: sent, apiKey: () => null),
        ],
      );
      final GalgameScrapeSearchResult result = await controller.search('ATRI');
      expect(free.asked, <String>['ATRI']);
      expect(result.failures, isEmpty);
      for (final GalgameMetadataSource source in <GalgameMetadataSource>[
        GalgameMetadataSource.igdb,
        GalgameMetadataSource.steamgriddb,
      ]) {
        await expectLater(
          controller.search('ATRI', sources: <GalgameMetadataSource>{source}),
          throwsA(
            isA<GalgameMetadataException>().having(
              (GalgameMetadataException e) => e.message,
              'message',
              contains('not configured'),
            ),
          ),
        );
      }
      await expectLater(
        controller.fetchById(GalgameMetadataSource.igdb, 'igdb1942'),
        throwsA(isA<GalgameMetadataException>()),
      );
      await expectLater(
        controller.fetchById(GalgameMetadataSource.steamgriddb, 'sgdb7'),
        throwsA(isA<GalgameMetadataException>()),
      );
      expect(sent, isEmpty);
    });

    test('偏好：默认关；开关与凭据齐全才给出凭据，关掉立即收回', () async {
      final FushiDatabase db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      final PreferencesRepository prefs = PreferencesRepository(db);
      addTearDown(() async {
        prefs.dispose();
        await db.close();
      });
      await prefs.loadFromDb();
      final GalgameSourceCredentials source = prefs;
      expect(source.igdbCredentials, isNull);
      expect(source.steamGridDbApiKey, isNull);

      await prefs.setGalgameIgdbClientId(' id ');
      await prefs.setGalgameIgdbClientSecret('secret\n');
      await prefs.setGalgameSteamGridDbApiKey('key');
      expect(source.igdbCredentials, isNull, reason: '只填凭据、没开开关');
      expect(source.steamGridDbApiKey, isNull);

      await prefs.setGalgameIgdbEnabled(true);
      await prefs.setGalgameSteamGridDbEnabled(true);
      expect(
        source.igdbCredentials,
        const IgdbAppCredentials(clientId: 'id', clientSecret: 'secret'),
      );
      expect(source.steamGridDbApiKey, 'key');

      await prefs.setGalgameIgdbClientSecret('');
      await prefs.setGalgameSteamGridDbEnabled(false);
      expect(source.igdbCredentials, isNull, reason: '两项缺一不可');
      expect(source.steamGridDbApiKey, isNull);
    });

    test('凭据键不同步、不出备份、ctl 打码；开关不同步', () {
      for (final String key in <String>[
        'galgame_igdb_client_id',
        'galgame_igdb_client_secret',
        'galgame_steamgriddb_api_key',
      ]) {
        expect(PrefRedactionPolicy.isDeviceLocalOrCredential(key), isTrue);
        expect(PortableSettingsPolicy.isPortable(key), isFalse);
        expect(
          isCtlSecretSetting('game.$key', declaredSecret: false),
          isTrue,
          reason: '$key 的设置行读值必须打码',
        );
      }
      for (final String key in <String>[
        'galgame_igdb_enabled',
        'galgame_steamgriddb_enabled',
      ]) {
        expect(PortableSettingsPolicy.isPortable(key), isFalse);
      }
      expect('$_app', isNot(contains('CLIENT')));
    });
  });

  group('IGDB', () {
    test('换 token 后搜索与取详情；密钥只在表单体里，token 复用', () async {
      final List<http.Request> sent = <http.Request>[];
      final IgdbMetadataAdapter source = _igdb(
        (http.Request r) => _isToken(r) ? _token() : _json(<Object?>[_game()]),
        log: sent,
      );
      final SourceCandidate hit = (await source.searchByName(
        'ATRI"; where id = 1; \\',
      )).single;
      expect(hit.externalId, 'igdb1942');
      expect(hit.releaseDate, '2020-06-18');
      expect(
        hit.coverUrl,
        'https://images.igdb.com/igdb/image/upload/t_cover_big/co1abc.jpg',
      );

      final GalgameMetadataDraft draft = (await source.fetchById('igdb1942'))!;
      expect(draft.name, 'ATRI');
      expect(draft.aliases, <String>['アトリ']);
      expect(draft.developer, 'Frontwing');
      expect(draft.score, 8.25);
      expect(draft.tags, <String>['Visual Novel', 'Science fiction']);
      expect(draft.nsfw, isNull);
      expect(
        draft.backdropUrl,
        'https://images.igdb.com/igdb/image/upload/t_1080p/ar2xyz.jpg',
      );
      expect(draft.pageUrl, 'https://www.igdb.com/games/atri');

      expect(sent.map((http.Request r) => '${r.method} ${r.url}'), <String>[
        'POST https://id.twitch.tv/oauth2/token',
        'POST https://api.igdb.com/v4/games',
        'POST https://api.igdb.com/v4/games',
      ]);
      expect(sent.first.bodyFields, <String, String>{
        'client_id': 'CLIENT-ID',
        'client_secret': 'CLIENT-SECRET',
        'grant_type': 'client_credentials',
      });
      expect(sent[1].headers['Client-ID'], 'CLIENT-ID');
      expect(sent[1].headers['Authorization'], 'Bearer TOKEN');
      expect(
        sent[1].body,
        startsWith('search "ATRI ; where id = 1;"; fields '),
        reason: '名字里的引号不能跳出字符串',
      );
      expect(sent[1].body, contains('limit 10;'));
      expect(sent[2].body, contains('where id = 1942;'));
    });

    test('只知道年份的发行日不落；成人主题标 nsfw', () async {
      final Map<String, Object?> game = _game(
        releaseDate: _yearEnd,
        dateFormat: 2,
      );
      game['themes'] = <Object?>[
        <String, Object?>{'id': 42, 'name': 'Erotic'},
      ];
      final GalgameMetadataDraft draft = (await _igdb(
        (http.Request r) => _isToken(r) ? _token() : _json(<Object?>[game]),
      ).fetchById('igdb1942'))!;
      expect(draft.releaseDate, isNull);
      expect(draft.nsfw, isTrue);
    });

    test('token 到期 / 换凭据 / 被 401 各换一次；一直 401 就报凭据被拒', () async {
      final List<http.Request> sent = <http.Request>[];
      DateTime now = DateTime(2026);
      IgdbAppCredentials app = _app;
      int issued = 0;
      String accepted = 'T1';
      final IgdbMetadataAdapter source = _igdb(
        (http.Request r) => _isToken(r)
            ? _token('T${++issued}')
            : _json(
                <Object?>[],
                r.headers['Authorization'] == 'Bearer $accepted' ? 200 : 401,
              ),
        log: sent,
        credentials: () => app,
        now: () => now,
      );
      await source.searchByName('a');
      expect(issued, 1);

      now = now.add(const Duration(seconds: 4941));
      accepted = 'T2';
      await source.searchByName('a');
      expect(issued, 2, reason: '到期前一分钟换新');

      app = const IgdbAppCredentials(clientId: 'B', clientSecret: 'S');
      accepted = 'T3';
      await source.searchByName('a');
      expect(issued, 3);
      expect(sent.last.headers['Client-ID'], 'B');

      accepted = 'T4';
      await source.searchByName('a');
      expect(issued, 4, reason: '401 后换新 token 再问一次');

      accepted = 'never';
      await expectLater(
        source.searchByName('a'),
        throwsA(
          isA<GalgameMetadataException>()
              .having((GalgameMetadataException e) => e.statusCode, 'code', 401)
              .having(
                (GalgameMetadataException e) => e.message,
                'message',
                contains('rejected the credentials'),
              ),
        ),
      );
      expect(issued, 5, reason: '只重试一次');
    });

    test('没有这一条返回 null；错 ID 不发请求；串号报错', () async {
      final List<http.Request> sent = <http.Request>[];
      final IgdbMetadataAdapter source = _igdb(
        (http.Request r) => _isToken(r)
            ? _token()
            : _json(
                r.body.contains('id = 5;')
                    ? <Object?>[_game()]
                    : const <Object?>[],
              ),
        log: sent,
      );
      await expectLater(
        source.fetchById('igdb1; fields *'),
        throwsA(isA<GalgameMetadataException>()),
      );
      expect(sent, isEmpty);
      expect(await source.fetchById('igdb4'), isNull);
      await expectLater(
        source.fetchById('igdb5'),
        throwsA(isA<GalgameMetadataException>()),
      );
      expect(source.validateId('1942'), isFalse);
    });
  });

  group('SteamGridDB', () {
    test('搜索、取封面与横幅；成人图 / 恶搞图 / 动图在请求里排除', () async {
      final List<http.Request> sent = <http.Request>[];
      final SteamGridDbMetadataAdapter source = _sgdb((http.Request r) {
        final Object data = switch (r.url.pathSegments[2]) {
          'search' => <Object?>[
            <String, Object?>{'id': 7, 'name': 'ATRI / My Dear', 'types': []},
          ],
          'games' => <String, Object?>{'id': 7, 'name': 'ATRI'},
          'grids' => <Object?>[
            <String, Object?>{'id': 1, 'url': 'https://cdn2.example/g.png'},
          ],
          _ => <Object?>[],
        };
        return _json(<String, Object?>{'success': true, 'data': data});
      }, log: sent);
      expect(
        (await source.searchByName('ATRI / My Dear')).single.externalId,
        'sgdb7',
      );
      final GalgameMetadataDraft draft = (await source.fetchById('sgdb7'))!;
      expect(draft.name, 'ATRI');
      expect(draft.coverUrl, 'https://cdn2.example/g.png');
      expect(draft.backdropUrl, isNull);

      expect(
        sent.first.url.toString(),
        'https://www.steamgriddb.com/api/v2/search/autocomplete/'
        'ATRI%20%2F%20My%20Dear',
      );
      for (final http.Request r in sent) {
        expect(r.method, 'GET');
        expect(r.headers['Authorization'], 'Bearer $_key');
        expect(r.url.toString(), isNot(contains(_key)));
      }
      expect(sent[2].url.path, '/api/v2/grids/game/7');
      expect(sent[2].url.queryParameters, <String, String>{
        'dimensions': '600x900,342x482,660x930',
        'types': 'static',
        'nsfw': 'false',
        'humor': 'false',
        'limit': '1',
      });
      expect(sent[3].url.path, '/api/v2/heroes/game/7');
    });

    test('404 = 没有；401 = 凭据被拒；只有点的词不发请求', () async {
      final List<http.Request> sent = <http.Request>[];
      int status = 404;
      final SteamGridDbMetadataAdapter source = _sgdb(
        (_) => _json(<String, Object?>{'success': false}, status),
        log: sent,
      );
      expect(await source.searchByName('..'), isEmpty);
      expect(sent, isEmpty);
      expect(await source.searchByName('ATRI'), isEmpty);
      expect(await source.fetchById('sgdb7'), isNull);
      status = 401;
      await expectLater(
        source.searchByName('ATRI'),
        throwsA(
          isA<GalgameMetadataException>().having(
            (GalgameMetadataException e) => e.message,
            'message',
            contains('rejected the credentials'),
          ),
        ),
      );
    });
  });

  test('失败消息只有异常类型：底层异常里的密钥、地址、游戏名不外泄', () async {
    Never boom(http.Request r) =>
        throw http.ClientException('failed CLIENT-SECRET $_key ATRI', r.url);
    for (final GalgameMetadataAdapter source in <GalgameMetadataAdapter>[
      _igdb(boom),
      _sgdb(boom),
    ]) {
      await expectLater(
        source.searchByName('ATRI'),
        throwsA(
          predicate<Object>(
            (Object e) =>
                e is GalgameMetadataException &&
                e.message.contains('ClientException') &&
                !'$e'.contains('SECRET') &&
                !'$e'.contains(_key) &&
                !'$e'.contains('ATRI') &&
                !'$e'.contains('http'),
          ),
        ),
      );
    }
  });

  test('条目页：IGDB 用资料里存下的地址，SteamGridDB 从 ID 推；贴地址能认回 ID', () {
    final GalgameScrapeController controller = GalgameScrapeController();
    GalgameSourceRow row(String source, String id, GalgameMetadataDraft d) =>
        GalgameSourceRow(
          gameId: 'g',
          source: source,
          externalId: id,
          dataJson: d.encode(),
          fetchedAt: 0,
        );
    expect(
      controller.pageUrlOf(
        row(
          'igdb',
          'igdb1942',
          const GalgameMetadataDraft(
            pageUrl: 'https://www.igdb.com/games/atri',
          ),
        ),
      ),
      'https://www.igdb.com/games/atri',
    );
    expect(
      controller.pageUrlOf(
        row('igdb', 'igdb1942', const GalgameMetadataDraft()),
      ),
      isNull,
    );
    final String page = controller.pageUrlOf(
      row('steamgriddb', 'sgdb7', const GalgameMetadataDraft()),
    )!;
    expect(page, 'https://www.steamgriddb.com/game/7');
    expect(normalizeGalgameScrapeQuery(page), 'sgdb7');
  });
}
