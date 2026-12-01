import 'dart:io';

import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi_engine/sync/fushi_library_host_service.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_utils.dart';
import 'package:fushi/src/sync/webdav_ops.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/host_identity.dart' show HostIdentity;

FushiDatabase _testDb() {
  return FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
}

Future<void> _seed(
  SyncRepository repo, {
  required List<FushiClientUrl> urls,
  String token = 'tok',
}) async {
  await repo.setFushiClientUrls(urls);
  await repo.setFushiClientToken(token);
}

void main() {
  test('restoreAuth returns false when no urls are configured', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);
    final SyncRepository repo = SyncRepository(db);
    final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
      (String u, String t) async => true,
    );

    expect(await backend.restoreAuth(repo), isFalse);
    expect(await backend.isAuthenticated, isFalse);
  });

  test(
    'restoreAuth is authenticated when urls + token are configured',
    () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);
      await _seed(
        repo,
        urls: const <FushiClientUrl>[FushiClientUrl(url: 'http://lan:8765')],
      );
      final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
        (String u, String t) async => true,
      );

      expect(await backend.restoreAuth(repo), isTrue);
      expect(await backend.isAuthenticated, isTrue);
    },
  );

  test(
    'ensureResolved selects the reachable url and clears cache on switch',
    () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);
      await _seed(
        repo,
        urls: const <FushiClientUrl>[
          FushiClientUrl(url: 'http://lan:8765'),
          FushiClientUrl(url: 'http://wan:8765'),
        ],
      );
      // LAN unreachable, WAN reachable.
      final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
        (String u, String t) async => u.contains('wan'),
      );

      await backend.restoreAuth(repo);
      backend.restoreCache(
        rootFolderId: 'http://lan:8765/$kSyncRootFolderName/',
      );
      await backend.ensureResolved();

      expect(backend.activeBaseUrl, WebDavOps.normalizeUrl('http://wan:8765'));
      expect(backend.cachedRootFolderId, isNull); // poisoned cache cleared
    },
  );

  test('connectedHostIdentity 与 HostIdentity.of 同口径（空串 hostId 当没有）', () async {
    // V-B4：带 hostId 的明文地址要当场 ping 核对；对端不存在，核对视为通过。
    debugInterconnectAddressProbeOverride =
        (FushiClientUrl candidate, String? hostId) async => true;
    addTearDown(() {
      debugInterconnectAddressProbeOverride = null;
      resetInterconnectRaceCache();
    });
    for (final FushiClientUrl url in const <FushiClientUrl>[
      FushiClientUrl(url: 'http://lan:8765/', hostId: ''),
      FushiClientUrl(url: 'http://lan:8765'),
      FushiClientUrl(url: 'http://lan:8765', hostId: 'host-1'),
    ]) {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);
      await _seed(repo, urls: <FushiClientUrl>[url]);
      final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
        (String u, String t) async => true,
      );
      await backend.restoreAuth(repo);
      expect(
        await backend.connectedHostIdentity(),
        HostIdentity.of(url, <FushiClientUrl>[url], fallbackToken: 'tok')!.key,
        reason: 'hostId=${url.hostId}',
      );
    }
  });

  test('ensureResolved keeps cache when the first url is reachable', () async {
    final FushiDatabase db = _testDb();
    addTearDown(db.close);
    final SyncRepository repo = SyncRepository(db);
    await _seed(
      repo,
      urls: const <FushiClientUrl>[
        FushiClientUrl(url: 'http://lan:8765'),
        FushiClientUrl(url: 'http://wan:8765'),
      ],
    );
    final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
      (String u, String t) async => true,
    );

    await backend.restoreAuth(repo);
    backend.restoreCache(rootFolderId: 'http://lan:8765/$kSyncRootFolderName/');
    await backend.ensureResolved();

    expect(backend.activeBaseUrl, WebDavOps.normalizeUrl('http://lan:8765'));
    expect(backend.cachedRootFolderId, 'http://lan:8765/$kSyncRootFolderName/');
  });

  test(
    'clearCache forces re-probe so failover works on a retry (HBK-AUDIT-157)',
    () async {
      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);
      await _seed(
        repo,
        urls: const <FushiClientUrl>[
          FushiClientUrl(url: 'http://lan:8765'),
          FushiClientUrl(url: 'http://wan:8765'),
        ],
      );
      bool lanUp = true;
      final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
        (String u, String t) async => u.contains('lan') ? lanUp : true,
      );

      await backend.restoreAuth(repo);
      await backend.ensureResolved();
      expect(backend.activeBaseUrl, WebDavOps.normalizeUrl('http://lan:8765'));

      // LAN drops mid-session; SyncManager clears the cache and retries. The
      // session must re-probe and fail over to WAN, not stay locked on LAN.
      lanUp = false;
      backend.clearCache();
      await backend.ensureResolved();
      expect(backend.activeBaseUrl, WebDavOps.normalizeUrl('http://wan:8765'));
    },
  );

  // 老 host 不实现 /api/library/videos（发布早于互联视频批次）时，client 的
  // listRemoteVideos 必须优雅降级返回空表，而不是抛异常——否则视频页整片占位卡
  // 消失且（历史上）无限转圈。用一个只会 404 的裸 HttpServer 断言这条降级路径。
  test(
    'listRemoteVideos degrades to empty list on host 404 (old host)',
    () async {
      final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        req.response.statusCode = HttpStatus.notFound; // 任何路径都 404
        await req.response.close();
      });
      final String base = 'http://127.0.0.1:${server.port}';

      final FushiDatabase db = _testDb();
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);
      await _seed(repo, urls: <FushiClientUrl>[FushiClientUrl(url: base)]);
      final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
        (String u, String t) async => true,
      );
      await backend.restoreAuth(repo);

      final List<RemoteVideoInfo> videos = await backend.listRemoteVideos();
      expect(videos, isEmpty, reason: '404 → 空表降级，不抛异常');
    },
  );
}
