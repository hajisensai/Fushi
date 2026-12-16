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
}
