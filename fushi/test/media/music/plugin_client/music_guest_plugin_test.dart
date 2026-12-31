// 拍板台 tDyEtCXue1：凭媒体口令临时借用别的设备上锁的音乐插件——曲库解锁期间出现，上锁 / 到期当场
// 撤下，曲目哪儿都不留痕。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_cover.dart';
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_remote_tracks.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugin_relay_client.dart';
import 'package:fushi/src/media/music/plugin_client/music_plugins.dart';
import 'package:fushi/src/media/music/server/interconnect_music_client.dart';
import 'package:fushi/src/media/privacy/music_track_privacy.dart';
import 'package:fushi/src/sync/interconnect_host_channel.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/net/app_http_image.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/interconnect_plugin_relay.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _NoHosts extends Fake implements MusicPluginRelayTransport {
  @override
  void close() {}
}

class _Hosts extends InterconnectMusicHosts {
  _Hosts() : super(() => throw StateError('unexpected network request'));

  late InterconnectMusicBrowser browser;

  @override
  List<InterconnectMusicBrowser> get unlockedHosts =>
      <InterconnectMusicBrowser>[if (browser.unlocked.value) browser];

  @override
  bool isUnlocked(String hostId) =>
      hostId == browser.serverId && browser.unlocked.value;
}

void main() {
  // 图片缓存一建出来就去问目录。
  TestWidgetsFlutterBinding.ensureInitialized();
  final Directory cacheDir = Directory.systemTemp.createTempSync('guest_cover');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall _) async => cacheDir.path,
      );
  tearDownAll(() => cacheDir.deleteSync(recursive: true));

  const String pin =
      '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
  const FushiClientUrl paired = FushiClientUrl(
    url: 'https://example.invalid',
    hostId: 'h',
    token: 'one',
    fingerprintSha256: pin,
  );
  final InterconnectHostRef host = InterconnectHostRef.ofRow(paired);
  late FushiDatabase db;
  late List<http.Request> calls;
  late _Hosts hosts;
  late InterconnectMusicPluginRelay relay;
  InterconnectMusicHosts? saved;
  bool oldHost = false;
  int invokeStatus = 200;

  setUp(() async {
    oldHost = false;
    invokeStatus = 200;
    saved = InterconnectMusicHosts.instance;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    calls = <http.Request>[];
    final SyncRepository repo = SyncRepository(db);
    await repo.setFushiClientUrls(const <FushiClientUrl>[paired]);
    final ChannelInterconnectMusicTransport secure =
        musicUnlockTransportForTest(
          repo,
          host,
          await repo.getHostIdentityBook(),
          (String _) => MockClient((http.Request req) async {
            calls.add(req);
            http.Response json(Object body, [int status = 200]) =>
                http.Response(jsonEncode(body), status);
            switch (req.url.path) {
              case '/api/library/music/unlock':
                return req.method == 'GET'
                    ? http.Response('', 204)
                    : json(<String, Object>{
                        'ticket': 'read',
                        'expiresAt': DateTime.now()
                            .add(const Duration(minutes: 10))
                            .millisecondsSinceEpoch,
                      });
              case kInterconnectPluginRelayPath:
                return json(<String, Object?>{
                  oldHost ? 'plugins' : 'guestPlugins': <Object?>[
                    MusicPluginPackageInfo(
                      manifest: MusicPluginManifest(
                        id: 'secret',
                        name: 'Secret',
                        version: '1.0.0',
                        api: 1,
                        capabilities: const <String>[
                          'search',
                          'stream',
                          'like',
                          'account',
                        ],
                        searchTypes: const <String>['song'],
                        permissions: const <String>[],
                        networkDomains: const <String>['example.com'],
                      ),
                      digest: 'd',
                      signer: null,
                      files: const <String>['main.js'],
                    ).toJson(),
                  ],
                });
              case kInterconnectPluginRelayCoversPath:
                return json(<String, Object>{
                  'covers': <String, String>{
                    'https://img.example.com/a.jpg':
                        'https://img.example.com/a.jpg',
                  },
                });
              case kInterconnectPluginRelayInvokePath:
                return invokeStatus == 200
                    ? json(<String, Object?>{'value': 1})
                    : json(<String, String>{
                        'error': kPluginRelaySessionExpired,
                      }, invokeStatus);
            }
            return http.Response('', 204);
          }),
        )!;
    hosts = _Hosts()
      ..browser = InterconnectMusicBrowser(
        serverId: host.key,
        displayName: 'Desk',
        transport: ChannelInterconnectMusicTransport(
          InterconnectHostChannel(repo: repo, host: host),
        ),
        privateTransport: secure,
      );
    InterconnectMusicHosts.instance = hosts;
    relay = InterconnectMusicPluginRelay(
      transport: _NoHosts(),
      enabled: () async => false,
      guestHosts: () => hosts,
    );
  });

  tearDown(() async {
    relay.dispose();
    await hosts.browser.dispose();
    InterconnectMusicHosts.instance = saved;
    InterconnectMusicHosts.hasLocalPlugin = null;
    await db.close();
  });

  test('解锁后出现、上锁当场撤下；没有收藏能力', () async {
    expect(await relay.list(), isEmpty);
    final Future<void> appeared = relay.changes.first;
    await hosts.browser.unlock('1234');
    await appeared;
    final MusicPluginRelayedPlugin p = (await relay.list()).single;
    expect(p.via, 'Desk');
    expect(p.info.manifest.can(MusicPluginCapability.search), isTrue);
    expect(p.info.manifest.can(MusicPluginCapability.like), isFalse);
    expect(relay.isGuest('secret'), isTrue);
    expect(relay.isGuestOpen('secret'), isTrue);
    final MusicPluginRuntime runtime = await relay.open('secret');
    expect(await runtime.invoke('search', const <String, Object?>{}), 1);
    expect(calls.last.headers['X-Fushi-Music-Ticket'], 'read');

    final Future<void> gone = relay.changes.first;
    await hosts.browser.relock();
    await gone;
    expect(await relay.list(), isEmpty);
    expect(relay.isGuest('secret'), isTrue, reason: '队列里剩下的仍按借用算');
    expect(relay.isGuestOpen('secret'), isFalse);
    await expectLater(
      runtime.invoke('search', const <String, Object?>{}),
      throwsA(isA<MusicPluginUnavailableException>()),
    );
  });

  test('host 说读票失效：曲库与插件一起收回', () async {
    await hosts.browser.unlock('1234');
    await relay.list();
    final MusicPluginRuntime runtime = await relay.open('secret');
    invokeStatus = 403;
    await expectLater(
      runtime.invoke('search', const <String, Object?>{}),
      throwsA(isA<MusicPluginUnavailableException>()),
    );
    expect(hosts.browser.unlocked.value, isFalse);
    expect(await relay.list(), isEmpty);
  });

  test('曲目不留痕、不入库、不自动外发；封面不落磁盘；本机装了同一个就不算借用', () async {
    await hosts.browser.unlock('1234');
    await relay.list();
    final MusicPlayItem item = musicPluginPlayItem(
      'secret',
      const MusicPluginTrack(id: '1', title: 'T'),
    );
    expect(MusicTrackPrivacy.pathMayLeaveTrace(item.path), isFalse);
    expect(
      MusicTrackPrivacy.ofSource(
        item.path,
        isPluginLocked: (_) => false,
      ).mayAutoShare,
      isFalse,
    );
    expect(musicItemIsRemoteTrack(item), isFalse);
    expect(musicRemoteTrackCompanionOf(item), isNull);
    expect(hosts.isTransientUid(item.trackUid), isTrue);
    expect(isGuestMusicPlugin('other'), isFalse);

    const String cover = 'https://img.example.com/a.jpg';
    expect(musicRemoteCoverProvider(cover), isA<AppCachedHttpImage>());
    await (await relay.open('secret')).checkCoverUrls(<String>[cover]);
    expect(musicRemoteCoverProvider(cover), isA<AppHttpImage>());

    InterconnectMusicHosts.hasLocalPlugin = (String id) => id == 'secret';
    expect(isTransientMusicPath(item.path), isFalse);
  });

  test('老 host 不认票、回普通目录：当没有可借用的', () async {
    oldHost = true;
    await hosts.browser.unlock('1234');
    expect(await relay.list(), isEmpty);
    expect(relay.isGuest('secret'), isFalse);
  });
}
