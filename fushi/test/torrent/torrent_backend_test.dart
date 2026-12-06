import 'dart:convert';

import 'package:test/test.dart';
import 'package:fushi_engine/media/torrent/qb_torrent_backend.dart';
import 'package:fushi_engine/media/torrent/qbittorrent_client.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/tracker_subscription.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 用 MockClient 驱动真实 [QBittorrentClient] 的假 qb 后端：登录永远成功，
/// 记录每个非登录请求供转发断言。
class _FakeQbServer {
  final List<http.Request> requests = <http.Request>[];

  /// path → 响应体（默认 200）；未登记的 path 返回 404。
  final Map<String, http.Response> responses = <String, http.Response>{};

  late final MockClient mock = MockClient((http.Request request) async {
    if (request.url.path == '/api/v2/auth/login') {
      return http.Response(
        'Ok.',
        200,
        headers: <String, String>{'set-cookie': 'SID=tok1; path=/'},
      );
    }
    requests.add(request);
    return responses[request.url.path] ?? http.Response('not found', 404);
  });

  /// 建一个包着真实 qb 客户端的 [QbTorrentBackend]。
  TorrentBackend backend() {
    return QbTorrentBackend(
      QBittorrentClient(
        baseUrl: 'http://qb.local:8080',
        username: 'admin',
        password: 'secret',
        client: mock,
      ),
    );
  }
}

void main() {
  group('QbTorrentBackend 转发', () {
    late _FakeQbServer server;
    late TorrentBackend backend;

    setUp(() {
      server = _FakeQbServer();
      backend = server.backend();
    });

    tearDown(() => backend.close());

    test('probeConnection 走 app/version 并返回版本号', () async {
      server.responses['/api/v2/app/version'] = http.Response('v4.6.5', 200);
      expect((await backend.probeConnection()).version, 'v4.6.5');
      expect(server.requests.single.url.path, '/api/v2/app/version');
    });

    test('probeConnection 失败返回失败结果、不抛', () async {
      // 未登记 path → 404。
      final TorrentProbeOutcome probe = await backend.probeConnection();
      expect(probe.version, isNull);
      expect(probe.ok, isFalse);
    });

    test('prepareCategory 转发 createCategory；409 已存在也算成功', () async {
      server.responses['/api/v2/torrents/createCategory'] = http.Response(
        '',
        409,
      );
      expect(await backend.prepareCategory('hibiki-anime'), isTrue);
      final http.Request seen = server.requests.single;
      expect(seen.url.path, '/api/v2/torrents/createCategory');
      expect(seen.bodyFields['category'], 'hibiki-anime');
    });

    test('addTorrent 拼出 sequentialDownload / firstLastPiecePrio 表单', () async {
      server.responses['/api/v2/torrents/add'] = http.Response('Ok.', 200);
      expect(
        await backend.addTorrent(
          'magnet:?xt=urn:btih:aaa',
          category: 'hibiki-anime',
          sequential: true,
          firstLastPiecePrio: true,
        ),
        isTrue,
      );
      final http.Request seen = server.requests.single;
      expect(seen.url.path, '/api/v2/torrents/add');
      expect(seen.bodyFields, <String, String>{
        'urls': 'magnet:?xt=urn:btih:aaa',
        'category': 'hibiki-anime',
        'sequentialDownload': 'true',
        'firstLastPiecePrio': 'true',
      });
    });

    test('addTorrent 默认关顺序下载：表单不带两个开关键', () async {
      server.responses['/api/v2/torrents/add'] = http.Response('Ok.', 200);
      expect(
        await backend.addTorrent('magnet:?xt=urn:btih:bbb', category: 'hibiki'),
        isTrue,
      );
      expect(server.requests.single.bodyFields, <String, String>{
        'urls': 'magnet:?xt=urn:btih:bbb',
        'category': 'hibiki',
      });
    });

    test('tracker 订阅在任务创建后附加到新磁力下载', () async {
      server.responses['/api/v2/torrents/add'] = http.Response('Ok.', 200);
      server.responses['/api/v2/torrents/addTrackers'] = http.Response('', 200);
      server.responses['/api/v2/torrents/properties'] = http.Response(
        '{"is_private":false,"has_metadata":true,"pieces_num":12}',
        200,
      );
      final TrackerSubscriptionService subscription =
          TrackerSubscriptionService(
            httpClientFactory: () async => MockClient(
              (_) async => http.Response(
                'udp://tracker.example:1337/announce\n'
                'https://tracker.example/announce\n',
                200,
              ),
            ),
          );
      final QbTorrentBackend subscribedBackend = QbTorrentBackend(
        QBittorrentClient(
          baseUrl: 'http://qb.local:8080',
          username: 'admin',
          password: 'secret',
          client: server.mock,
        ),
        trackerSubscriptionService: subscription,
        autoAddTrackerSubscription: true,
        trackerSubscriptionUrl: kDefaultTrackerSubscriptionUrl,
      );
      addTearDown(subscribedBackend.close);

      const String hash = '0123456789abcdef0123456789abcdef01234567';
      expect(
        await subscribedBackend.addTorrent(
          'magnet:?xt=urn:btih:$hash',
          category: 'hibiki',
        ),
        isTrue,
      );

      expect(
        server.requests.map((http.Request request) => request.url.path),
        <String>[
          '/api/v2/torrents/add',
          '/api/v2/torrents/properties',
          '/api/v2/torrents/addTrackers',
        ],
      );
      expect(server.requests.last.bodyFields['hash'], hash);
      expect(
        server.requests.last.bodyFields['urls'],
        'udp://tracker.example:1337/announce\n'
        'https://tracker.example/announce',
      );
    });

    test('BUG（私有种子 tracker 注入）：私有种子不追加订阅 tracker', () async {
      server.responses['/api/v2/torrents/add'] = http.Response('Ok.', 200);
      server.responses['/api/v2/torrents/addTrackers'] = http.Response('', 200);
      server.responses['/api/v2/torrents/properties'] = http.Response(
        '{"is_private":true,"has_metadata":true,"pieces_num":12}',
        200,
      );
      final QbTorrentBackend subscribedBackend = QbTorrentBackend(
        QBittorrentClient(
          baseUrl: 'http://qb.local:8080',
          username: 'admin',
          password: 'secret',
          client: server.mock,
        ),
        trackerSubscriptionService: TrackerSubscriptionService(
          httpClientFactory: () async => MockClient(
            (_) async =>
                http.Response('udp://tracker.example:1337/announce\n', 200),
          ),
        ),
        autoAddTrackerSubscription: true,
        trackerSubscriptionUrl: kDefaultTrackerSubscriptionUrl,
      );
      addTearDown(subscribedBackend.close);

      const String hash = '0123456789abcdef0123456789abcdef01234567';
      expect(
        await subscribedBackend.addTorrent(
          'magnet:?xt=urn:btih:$hash',
          category: 'hibiki',
        ),
        isTrue,
        reason: '任务照常创建，只是不追加 tracker',
      );
      expect(
        server.requests.map((http.Request request) => request.url.path),
        <String>['/api/v2/torrents/add', '/api/v2/torrents/properties'],
      );
    });

    test('listTorrents 传 category 并解析成 TorrentSnapshot', () async {
      server.responses['/api/v2/torrents/info'] = http.Response(
        jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'hash': 'aaa111',
            'name': 'Show S01',
            'progress': 0.5,
            'state': 'downloading',
            'save_path': '/downloads',
            'content_path': '/downloads/Show S01',
            'amount_left': 1024,
          },
        ]),
        200,
      );
      final List<TorrentSnapshot> torrents = await backend.listTorrents(
        category: 'hibiki-anime',
      );
      expect(
        server.requests.single.url.queryParameters['category'],
        'hibiki-anime',
      );
      expect(torrents.single.hash, 'aaa111');
      expect(torrents.single.savePath, '/downloads');
      expect(torrents.single.isComplete, isFalse);
    });

    test('listTorrents 不传 category 时无 query', () async {
      server.responses['/api/v2/torrents/info'] = http.Response('[]', 200);
      expect(await backend.listTorrents(), isEmpty);
      expect(server.requests.single.url.queryParameters, isEmpty);
    });

    test('listFiles 传 hash 并解析成 TorrentFileEntry', () async {
      server.responses['/api/v2/torrents/files'] = http.Response(
        jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'index': 0,
            'name': 'Season 01/EP01.mkv',
            'size': 734003200,
            'progress': 1.0,
          },
        ]),
        200,
      );
      final List<TorrentFileEntry> files = await backend.listFiles('aaa111');
      expect(server.requests.single.url.queryParameters['hash'], 'aaa111');
      expect(files.single.name, 'Season 01/EP01.mkv');
      expect(files.single.index, 0);
    });
  });
}
