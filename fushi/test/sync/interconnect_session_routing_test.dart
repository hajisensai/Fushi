import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/webdav_ops.dart';
import 'package:fushi_core/fushi_core.dart';

/// 会话选路只有生产路径一条（`_resolveSession` → `_resolveViaChannels` → 通道发
/// `PROPFIND /`）。[InterconnectSyncBackend.withProbe] 的探测只替换那次请求落到网络
/// 上的一跳，所以这里断言的是生产选路本身：逐台 host、凭据按候选取、一台拒绝不株连。
void main() {
  late FushiDatabase db;
  late SyncRepository repo;

  setUp(() {
    db = FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
    repo = SyncRepository(db);
    resetInterconnectRaceCache();
  });
  tearDown(() async {
    resetInterconnectRaceCache();
    await db.close();
  });

  Future<InterconnectSyncBackend> session(
    List<FushiClientUrl> urls,
    FushiProbe probe, {
    String token = 'tok',
  }) async {
    await repo.setFushiClientUrls(urls);
    await repo.setFushiClientToken(token);
    final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
      probe,
    );
    await backend.restoreAuth(repo);
    return backend;
  }

  test('第一台答了就停，选中它', () async {
    final List<String> probed = <String>[];
    final InterconnectSyncBackend backend = await session(
      const <FushiClientUrl>[
        FushiClientUrl(url: 'http://lan:8765'),
        FushiClientUrl(url: 'http://wan:8765'),
      ],
      (String url, String token) async {
        probed.add(url);
        return true;
      },
    );
    await backend.ensureResolved();
    expect(backend.activeBaseUrl, WebDavOps.normalizeUrl('http://lan:8765'));
    expect(probed, <String>['http://lan:8765']);
  });

  test('第一台连不上 → 问下一台', () async {
    final List<String> probed = <String>[];
    final InterconnectSyncBackend backend = await session(
      const <FushiClientUrl>[
        FushiClientUrl(url: 'http://lan:8765'),
        FushiClientUrl(url: 'http://wan:8765'),
      ],
      (String url, String token) async {
        probed.add(url);
        return url == 'http://wan:8765';
      },
    );
    await backend.ensureResolved();
    expect(backend.activeBaseUrl, WebDavOps.normalizeUrl('http://wan:8765'));
    expect(probed, <String>['http://lan:8765', 'http://wan:8765']);
  });

  test('停用的地址不探', () async {
    final List<String> probed = <String>[];
    final InterconnectSyncBackend backend = await session(
      const <FushiClientUrl>[
        FushiClientUrl(url: 'http://lan:8765', enabled: false),
        FushiClientUrl(url: 'http://wan:8765'),
      ],
      (String url, String token) async {
        probed.add(url);
        return true;
      },
    );
    await backend.ensureResolved();
    expect(backend.activeBaseUrl, WebDavOps.normalizeUrl('http://wan:8765'));
    expect(probed, <String>['http://wan:8765']);
  });

  // BUG-1550：一台拒绝只说明那一台的 token 过期 / 被吊销，全部试完都被拒才抛。
  test('每一台都拒了凭据才抛 SyncAuthError', () async {
    final List<String> probed = <String>[];
    final InterconnectSyncBackend backend = await session(
      const <FushiClientUrl>[
        FushiClientUrl(url: 'http://lan:8765'),
        FushiClientUrl(url: 'http://wan:8765'),
      ],
      (String url, String token) async {
        probed.add(url);
        throw SyncAuthError('unauthorized');
      },
    );
    await expectLater(backend.ensureResolved(), throwsA(isA<SyncAuthError>()));
    expect(probed, <String>['http://lan:8765', 'http://wan:8765']);
  });

  // BUG-1550 的核心回归：第一台排在前列且可达，但它那份凭据已被吊销；跳过它，第二台
  // 用自己那份 token 答上。
  test('一台拒绝不株连下一台，每台用自己的凭据', () async {
    final List<String> probed = <String>[];
    final Map<String, String> tokensSeen = <String, String>{};
    final InterconnectSyncBackend backend = await session(
      const <FushiClientUrl>[
        FushiClientUrl(url: 'http://peer-a:8765', token: 'token-a'),
        FushiClientUrl(url: 'http://peer-b:8765', token: 'token-b'),
      ],
      (String url, String token) async {
        probed.add(url);
        tokensSeen[url] = token;
        if (url == 'http://peer-a:8765') throw SyncAuthError('revoked');
        return true;
      },
      token: 'global-token',
    );
    await backend.ensureResolved();
    expect(backend.activeBaseUrl, WebDavOps.normalizeUrl('http://peer-b:8765'));
    expect(probed, <String>['http://peer-a:8765', 'http://peer-b:8765']);
    expect(tokensSeen['http://peer-a:8765'], 'token-a');
    expect(tokensSeen['http://peer-b:8765'], 'token-b');
  });

  test('行上没有 token 的老条目回落全局凭据', () async {
    final Map<String, String> tokensSeen = <String, String>{};
    final InterconnectSyncBackend backend = await session(
      const <FushiClientUrl>[FushiClientUrl(url: 'http://legacy:8765')],
      (String url, String token) async {
        tokensSeen[url] = token;
        return true;
      },
      token: 'global-token',
    );
    await backend.ensureResolved();
    expect(backend.activeBaseUrl, WebDavOps.normalizeUrl('http://legacy:8765'));
    expect(tokensSeen['http://legacy:8765'], 'global-token');
  });

  test('一份凭据都没有：不探，直接报未配对', () async {
    final List<String> probed = <String>[];
    final InterconnectSyncBackend backend = await session(
      const <FushiClientUrl>[FushiClientUrl(url: 'http://nocred:8765')],
      (String url, String token) async {
        probed.add(url);
        return true;
      },
      token: '',
    );
    await expectLater(
      backend.ensureResolved(),
      throwsA(
        isA<SyncAuthError>().having(
          (SyncAuthError e) => e.kind,
          'kind',
          SyncAuthFailureKind.pairingNotConfigured,
        ),
      ),
    );
    expect(probed, isEmpty);
  });

  test('全部连不上：可重试的 SyncPeerUnreachableError', () async {
    final InterconnectSyncBackend backend = await session(
      const <FushiClientUrl>[
        FushiClientUrl(url: 'http://lan:8765'),
        FushiClientUrl(url: 'http://wan:8765'),
      ],
      (String url, String token) async => false,
    );
    await expectLater(
      backend.ensureResolved(),
      throwsA(
        isA<SyncPeerUnreachableError>().having(
          (SyncPeerUnreachableError e) => e.isRetryable,
          'isRetryable',
          isTrue,
        ),
      ),
    );
  });

  // 同一台 host 的两条地址（同 hostId）：组内选路交给通道，第一条连不上换第二条，
  // 会话落在答话的那条地址上。
  test('同一台 host 的地址：通道组内换地址', () async {
    debugInterconnectAddressProbeOverride =
        (FushiClientUrl candidate, String? hostId) async => true;
    addTearDown(() => debugInterconnectAddressProbeOverride = null);
    final List<String> probed = <String>[];
    final InterconnectSyncBackend backend = await session(
      const <FushiClientUrl>[
        FushiClientUrl(url: 'http://192.168.1.5:8765', hostId: 'h1'),
        FushiClientUrl(url: 'http://203.0.113.5:8765', hostId: 'h1'),
      ],
      (String url, String token) async {
        probed.add(url);
        return url.contains('203.0.113.5');
      },
    );
    await backend.ensureResolved();
    expect(
      backend.activeBaseUrl,
      WebDavOps.normalizeUrl('http://203.0.113.5:8765'),
    );
    expect(probed.last, 'http://203.0.113.5:8765');
  });
}
