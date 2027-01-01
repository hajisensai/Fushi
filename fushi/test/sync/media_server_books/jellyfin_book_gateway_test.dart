// Jellyfin 书类进度接口：读分批、只收问过的条目；写先试新路径再试旧路径并记住，两条都没有
// 才算「不收进度」；接口实例按账号跟着登录会话走。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart';
import 'package:fushi/src/sync/media_server_books/jellyfin_account_apis.dart';
import 'package:fushi/src/sync/media_server_books/jellyfin_book_gateway.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_position.dart';
import 'package:fushi/src/sync/media_server_books/media_server_book_progress_sync.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/memory_prefs.dart';

http.Response _json(Object? body) => http.Response(
  jsonEncode(body),
  200,
  headers: <String, String>{'content-type': 'application/json'},
);

JellyfinBookGateway _gateway(MockClientHandler handler) => JellyfinBookGateway(
  'u1',
  JellyfinApi(
    serverUrl: 'http://nas:8096',
    accessToken: 'tok',
    client: MockClient(handler),
  ),
);

const MediaServerBookWrite _write = (
  itemId: 'i',
  ticks: 120000,
  markPlayed: false,
  playedAtMs: 1700000000000,
);

void main() {
  test('读：每批 50 个；没有的不编造，没问过的不收', () async {
    final List<int> batches = <int>[];
    final JellyfinBookGateway gateway = _gateway((http.Request r) async {
      final List<String> ids = r.url.queryParameters['Ids']!.split(',');
      batches.add(ids.length);
      return _json(<String, Object?>{
        'Items': <Object?>[
          <String, Object?>{'Id': 'stranger'},
          for (final String id in ids)
            if (id != 'i7')
              <String, Object?>{
                'Id': id,
                'UserData': <String, Object?>{
                  'PlaybackPositionTicks': 50000,
                  'Played': false,
                  'LastPlayedDate': '2023-11-14T22:13:20.0000000Z',
                },
              },
        ],
      });
    });
    final Map<String, MediaServerBookState> states = await gateway.readStates(
      <String>[for (int i = 0; i < 60; i++) 'i$i'],
    );
    expect(batches, <int>[50, 10]);
    expect(states, hasLength(59));
    expect(states.keys, isNot(contains('i7')));
    expect(states['i1']!.ticks, 50000);
    expect(states['i1']!.playedAtMs, 1700000000000);
  });

  test('写：新路径可用就用它，请求体只带要改的', () async {
    final List<http.Request> seen = <http.Request>[];
    final JellyfinBookGateway gateway = _gateway((http.Request r) async {
      seen.add(r);
      return _json(<String, Object?>{
        'PlaybackPositionTicks': 120000,
        'Played': false,
        'LastPlayedDate': '2023-11-14T22:13:20Z',
      });
    });
    final MediaServerBookState state = await gateway.write(_write);
    expect(seen.single.url.path, '/UserItems/i/UserData');
    expect(seen.single.url.queryParameters, <String, String>{'userId': 'u1'});
    expect(jsonDecode(seen.single.body), <String, Object?>{
      'PlaybackPositionTicks': 120000,
      'LastPlayedDate': '2023-11-14T22:13:20.000Z',
    });
    expect(state.mark, 'i|120000|0|1700000000000');
  });

  test('写：新路径 404 → 旧路径，之后不再试新的', () async {
    final List<String> paths = <String>[];
    final JellyfinBookGateway gateway = _gateway((http.Request r) async {
      paths.add(r.url.path);
      return r.url.path.startsWith('/UserItems')
          ? http.Response('', 404)
          : _json(<String, Object?>{'PlaybackPositionTicks': 120000});
    });
    await gateway.write(_write);
    await gateway.write(_write);
    expect(paths, <String>[
      '/UserItems/i/UserData',
      '/Users/u1/Items/i/UserData',
      '/Users/u1/Items/i/UserData',
    ]);
  });

  test('401：读 / 写 / 音轨表都报「登录被拒」，与连不上分开', () async {
    final JellyfinBookGateway gateway = _gateway(
      (_) async => http.Response('', 401),
    );
    for (final Future<Object?> Function() request
        in <Future<Object?> Function()>[
          () => gateway.readStates(<String>['i']),
          () => gateway.write(_write),
          () => gateway.audioTracks('i'),
        ]) {
      await expectLater(request(), throwsA(isA<MediaServerSignInRejected>()));
    }
  });

  test('写：两条路径都没有 → 不收进度；500 照常抛', () async {
    await expectLater(
      _gateway((_) async => http.Response('', 404)).write(_write),
      throwsA(isA<MediaServerProgressWriteUnsupported>()),
    );
    await expectLater(
      _gateway((_) async => http.Response('', 500)).write(_write),
      throwsA(isA<JellyfinApiException>()),
    );
  });

  test('音轨：条目没了 → null（与还没扫描完的空表分开）', () async {
    expect(
      await _gateway((_) async => http.Response('', 404)).audioTracks('x'),
      isNull,
    );
  });

  test('按账号给接口：换地址 / 重新登录换一份，登出为 null', () async {
    final FushiDatabase db = await openLoadedMemoryDb();
    final PreferencesRepository prefs = await openMemoryPrefs(db: db);
    final SyncRepository repo = SyncRepository(db);
    JellyfinServerConfig server(String url, String token) =>
        JellyfinServerConfig(
          serverUrl: url,
          username: 'a',
          userId: 'u1',
          accessToken: token,
        );
    final JellyfinAccountApis apis = JellyfinAccountApis(prefs.core);
    addTearDown(apis.close);
    expect(apis.apiOf('u1'), isNull);

    await repo.setJellyfinServers(<JellyfinServerConfig>[
      server('http://nas:8096', 'tok'),
    ]);
    final JellyfinApi first = apis.apiOf('u1')!;
    expect(apis.apiOf('u1'), same(first));
    expect(apis.apiOf('someone-else'), isNull);

    await repo.setJellyfinServers(<JellyfinServerConfig>[
      server('http://new:8096', 'tok2'),
    ]);
    final JellyfinApi second = apis.apiOf('u1')!;
    expect(second, isNot(same(first)));
    expect(second.serverUrl, 'http://new:8096');

    await repo.setJellyfinServers(const <JellyfinServerConfig>[]);
    expect(apis.apiOf('u1'), isNull);
  });
}
