import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/server/interconnect_music_client.dart';
import 'package:fushi/src/sync/interconnect_host_channel.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  late FushiDatabase db;
  late SyncRepository repo;
  late List<http.Request> calls;
  const String pin =
      '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
  const FushiClientUrl paired = FushiClientUrl(
    url: 'https://example.invalid',
    hostId: 'h',
    token: 'one',
    fingerprintSha256: pin,
  );
  final InterconnectHostRef host = InterconnectHostRef.ofRow(paired);
  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = SyncRepository(db);
    calls = <http.Request>[];
    await repo.setFushiClientUrls(const <FushiClientUrl>[paired]);
  });
  tearDown(() async {
    await db.close();
  });

  Future<InterconnectMusicBrowser> browser({
    int probe = 204,
    int read = 200,
  }) async {
    final ChannelInterconnectMusicTransport? secure =
        musicUnlockTransportForTest(
          repo,
          host,
          await repo.getHostIdentityBook(),
          (String fp) {
            expect(fp, pin);
            return MockClient((http.Request req) async {
              calls.add(req);
              expect(req.url.scheme, 'https');
              if (req.url.path.endsWith('/unlock')) {
                if (req.method == 'GET') return http.Response('', probe);
                return http.Response(
                  jsonEncode(<String, Object>{
                    'ticket': 'temporary',
                    'expiresAt': DateTime.now()
                        .add(const Duration(minutes: 10))
                        .millisecondsSinceEpoch,
                  }),
                  200,
                );
              }
              if (req.url.path.endsWith('/relock')) {
                return http.Response('', 204);
              }
              return http.Response('bytes', read);
            });
          },
        );
    final InterconnectMusicBrowser b = InterconnectMusicBrowser(
      serverId: host.key,
      displayName: 'test',
      transport: ChannelInterconnectMusicTransport(
        InterconnectHostChannel(repo: repo, host: host),
      ),
      privateTransport: secure,
    );
    addTearDown(b.dispose);
    return b;
  }

  test('拒绝未配对、明文、无指纹、无凭据连接', () async {
    for (final List<FushiClientUrl> rows in const <List<FushiClientUrl>>[
      <FushiClientUrl>[],
      <FushiClientUrl>[
        FushiClientUrl(
          url: 'http://example.invalid',
          hostId: 'h',
          token: 'one',
          fingerprintSha256: pin,
        ),
      ],
      <FushiClientUrl>[
        FushiClientUrl(
          url: 'https://example.invalid',
          hostId: 'h',
          token: 'one',
        ),
      ],
      <FushiClientUrl>[
        FushiClientUrl(
          url: 'https://example.invalid',
          hostId: 'h',
          fingerprintSha256: pin,
        ),
      ],
    ]) {
      await repo.setFushiClientUrls(rows);
      final InterconnectMusicBrowser b = await browser();
      expect(b.canUnlock, isFalse);
      expect(await b.unlock('1234'), isFalse);
      expect(calls, isEmpty);
    }
  });
  test('共享凭据被主机拒绝，口令不离开本机', () async {
    final InterconnectMusicBrowser b = await browser(probe: 403);
    expect(await b.unlock('1234'), isFalse);
    expect(calls.single.method, 'GET');
    expect(calls.single.body, isEmpty);
  });
  test('重新配对不沿用旧通道', () async {
    final InterconnectMusicBrowser b = await browser();
    await repo.setFushiClientUrls(const <FushiClientUrl>[
      FushiClientUrl(
        url: 'https://example.invalid',
        hostId: 'h',
        token: 'replacement',
        fingerprintSha256: pin,
      ),
    ]);
    expect(await b.unlock('1234'), isFalse);
    expect(calls, isEmpty);
  });
  test('先认证设备、再验证口令，读操作只用临时票，重锁撤销', () async {
    final InterconnectMusicBrowser b = await browser();
    expect(await b.unlock('1234'), isTrue);
    expect(b.unlocked.value, isTrue);
    expect(calls.first.method, 'GET');
    expect(calls.last.method, 'POST');
    expect(jsonDecode(calls.last.body), <String, String>{'passcode': '1234'});
    await b.coverBytes('art');
    expect(calls.last.headers['X-Fushi-Music-Ticket'], 'temporary');
    expect(calls.last.url.query, isEmpty);
    await expectLater(
      b.openTrack('abc', forDownload: true),
      throwsA(isA<InterconnectMusicHostError>()),
    );
    await b.relock();
    expect(calls.last.url.path, endsWith('/relock'));
    expect(calls.last.headers['X-Fushi-Music-Ticket'], 'temporary');
    expect(b.unlocked.value, isFalse);
  });
  test('已失效票据拒绝后客户端立即重锁', () async {
    final InterconnectMusicBrowser b = await browser(read: 403);
    expect(await b.unlock('1234'), isTrue);
    await expectLater(
      b.coverBytes('art'),
      throwsA(isA<InterconnectMusicUnreachable>()),
    );
    expect(b.unlocked.value, isFalse);
  });

  // 拍板台 design-music-private-playback：读票到期后只把正在听的合集播完。
  group('正在听的合集', () {
    late DateTime now;
    late bool playing;
    late int holdStatus;
    late int touchStatus;
    late bool hostHolds;

    setUp(() {
      now = DateTime(2026, 1, 1, 12);
      playing = true;
      holdStatus = 200;
      touchStatus = 204;
      hostHolds = true;
    });

    Future<InterconnectMusicBrowser> unlocked() async {
      final ChannelInterconnectMusicTransport secure =
          musicUnlockTransportForTest(
            repo,
            host,
            await repo.getHostIdentityBook(),
            (String _) => MockClient((http.Request req) async {
              calls.add(req);
              final String path = req.url.path;
              final String? ticket = req.headers['X-Fushi-Music-Ticket'];
              if (path.endsWith('/unlock')) {
                return req.method == 'GET'
                    ? http.Response('', 204)
                    : http.Response(
                        jsonEncode(<String, Object>{
                          'ticket': 'read',
                          'expiresAt': now
                              .add(const Duration(minutes: 30))
                              .millisecondsSinceEpoch,
                          if (hostHolds) 'playback': true,
                        }),
                        200,
                      );
              }
              if (path.endsWith('/playback')) {
                if (req.method == 'PUT') {
                  return http.Response('', touchStatus);
                }
                if (req.method == 'DELETE') return http.Response('', 204);
                return http.Response(
                  jsonEncode(<String, Object>{
                    'ticket': 'hold',
                    'trackIds': <String>['t1', 't2'],
                    'coverRefs': <String>['a:alb'],
                  }),
                  holdStatus,
                );
              }
              if (path.endsWith('/streamurl')) {
                return http.Response(
                  jsonEncode(<String, Object>{
                    'url': 'https://x/api/library/stream?token=s',
                    'ticket': 's-$ticket-${calls.length}',
                  }),
                  200,
                );
              }
              if (path.contains('/tracks/')) {
                final String id = req.url.pathSegments.last;
                return http.Response(
                  jsonEncode(<String, Object>{'id': id, 'title': id}),
                  ticket == null ? 404 : 200,
                );
              }
              return http.Response('', 204);
            }),
          )!;
      final InterconnectMusicBrowser b = InterconnectMusicBrowser(
        serverId: host.key,
        displayName: 'test',
        transport: ChannelInterconnectMusicTransport(
          InterconnectHostChannel(repo: repo, host: host),
        ),
        privateTransport: secure,
        now: () => now,
      );
      addTearDown(b.dispose);
      expect(await b.unlock('1234'), isTrue);
      return b;
    }

    Future<void> listen(InterconnectMusicBrowser b, [String track = 't1']) =>
        b.keepPlaying(track, albumId: 'alb', playing: () => playing);

    Iterable<http.Request> sent(String method, String end) => calls.where(
      (http.Request r) => r.method == method && r.url.path.endsWith(end),
    );

    test('到期后合集内照样切歌取流，合集外与浏览不行', () async {
      final InterconnectMusicBrowser b = await unlocked();
      await listen(b);
      // 状态反复变化不重复申请。
      await listen(b, 't2');
      expect(sent('POST', '/playback'), hasLength(1));
      expect(
        jsonDecode(sent('POST', '/playback').single.body),
        <String, String>{'trackId': 't1', 'albumId': 'alb'},
      );

      now = now.add(const Duration(minutes: 31));
      await expectLater(
        b.albumTracks('alb'),
        throwsA(isA<InterconnectMusicUnreachable>()),
      );
      expect(b.unlocked.value, isFalse);
      expect(b.canPlay('t2'), isTrue);
      expect(b.canPlay('t9'), isFalse);
      // 夹在中间的公开曲目、没轮到的下一首都不会把合集丢了。
      await listen(b, 't2');
      expect(b.canPlay('t1'), isTrue);
      await b.openTrack('t2');
      expect(calls.last.headers['X-Fushi-Music-Ticket'], 'hold');
      // 到期不是手动上锁：不去 host 收，免得连正在听的一起收掉。
      expect(sent('POST', '/relock'), isEmpty);
      await expectLater(
        b.openTrack('t2', forDownload: true),
        throwsA(isA<InterconnectMusicHostError>()),
      );

      b.stopPlaying();
      expect(b.canPlay('t2'), isFalse);
      await pumpEventQueue();
      expect(sent('DELETE', '/playback'), hasLength(1));
    });

    test('手动上锁当场全收回', () async {
      final InterconnectMusicBrowser b = await unlocked();
      await listen(b);
      await b.relock();
      expect(b.canPlay('t1'), isFalse);
      expect(sent('POST', '/relock'), hasLength(1));
      expect(sent('DELETE', '/playback'), hasLength(1));
    });

    test('在播就续着，停 30 分钟放掉；host 说撤了就停', () async {
      final InterconnectMusicBrowser b = await unlocked();
      await listen(b);
      now = now.add(const Duration(minutes: 31));
      await b.checkHold();
      expect(sent('PUT', '/playback'), hasLength(1));
      playing = false;
      now = now.add(const Duration(minutes: 29));
      await b.checkHold();
      expect(b.canHold('t1'), isTrue);
      expect(sent('PUT', '/playback'), hasLength(1));
      now = now.add(const Duration(minutes: 1));
      await b.checkHold();
      expect(b.canHold('t1'), isFalse);

      final InterconnectMusicBrowser c = await unlocked();
      playing = true;
      await listen(c);
      touchStatus = 403;
      now = now.add(const Duration(minutes: 6));
      await c.checkHold();
      expect(c.canHold('t1'), isFalse);
      // 整库还在期限里，不受影响。
      expect(c.unlocked.value, isTrue);
    });

    test('老 host 不认得就不申请，到期照旧停', () async {
      hostHolds = false;
      final InterconnectMusicBrowser b = await unlocked();
      await listen(b);
      expect(sent('POST', '/playback'), isEmpty);
      now = now.add(const Duration(minutes: 31));
      await expectLater(
        b.openTrack('t1'),
        throwsA(isA<InterconnectMusicUnreachable>()),
      );
      expect(b.canPlay('t1'), isFalse);
      // 收读票的请求不等它回来，让它先发出去。
      await pumpEventQueue();
      expect(sent('POST', '/relock'), hasLength(1));
    });

    test('另外排进来的歌不在合集里：只留它自己', () async {
      holdStatus = 404;
      final InterconnectMusicBrowser b = await unlocked();
      await listen(b, 'extra');
      final List<http.Request> asks = sent('POST', '/playback').toList();
      expect(asks, hasLength(2));
      expect(jsonDecode(asks.last.body), <String, String>{'trackId': 'extra'});
    });
  });
}
