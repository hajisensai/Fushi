/// 批 3 B5：已解析会话里配对列表学到 / 认领到真实 hostId 时，会话身份跟着换到
/// hostId（复审 major-1）。
///
/// 「连上后学到真实 hostId」恰好发生在会话刚选完路之后（地址学习后台跑）。配对写口
/// 已把旧键名下的状态并进 hostId 键；若单例 backend 的会话身份停在选路那一刻的地址
/// 伪 id / 凭据作用域上，此后词典阶段、远端书来源、复习目录按旧键写，成了孤儿。
library;

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';

const String _url = 'http://127.0.0.1:9';

/// 等 [read] 变成 [want]（写入广播触发的重读是异步的）；最多约 2 秒。
Future<void> _until(String? Function() read, String want) async {
  for (int i = 0; i < 200 && read() != want; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  setUp(resetInterconnectRaceCache);

  Future<(SyncRepository, InterconnectSyncBackend)> resolvedLegacy({
    List<FushiClientUrl> extra = const <FushiClientUrl>[],
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    addTearDown(db.close);
    final SyncRepository repo = SyncRepository(db);
    await repo.setFushiClientUrls(<FushiClientUrl>[
      const FushiClientUrl(url: _url, token: 'tok'),
      ...extra,
    ]);
    final InterconnectSyncBackend backend = InterconnectSyncBackend.withProbe(
      (String u, String t) async => u.startsWith(_url),
      followPairingWrites: true,
    );
    addTearDown(backend.stopFollowingPairingWrites);
    expect(await backend.restoreAuth(repo), isTrue);
    // 老条目（无 hostId、认领不到）：会话身份是地址伪 id。
    expect(await backend.connectedHostIdentity(), _url);
    return (repo, backend);
  }

  test('已解析会话里老地址学到 hostId：会话身份换成 hostId，旧 pin 作废', () async {
    final (SyncRepository repo, InterconnectSyncBackend backend) =
        await resolvedLegacy();
    final InterconnectHostPin before = (await backend.liveHostScope()).pin;

    // 地址学习的写法：经唯一写口给锚点行补上 hostId（不改地址 / 指纹 / 凭据，
    // 会话签名不变、会话不作废）。
    await repo.updateFushiClientUrls(
      (List<FushiClientUrl> rows) => <FushiClientUrl>[
        for (final FushiClientUrl r in rows)
          r.url == _url ? r.copyWith(hostId: 'H') : r,
      ],
    );
    await _until(() => backend.resolvedHostIdentity, 'H');

    expect(backend.resolvedHostIdentity, 'H');
    expect(await backend.connectedHostIdentity(), 'H');
    expect(
      () => backend.checkHostPin(before),
      throwsA(isA<InterconnectHostChangedException>()),
      reason: '身份换了：在途的钉住调用必须放弃，不把旧键下的判定落到新键上',
    );
    final InterconnectHostPin after = (await backend.liveHostScope()).pin;
    expect(() => backend.checkHostPin(after), returnsNormally);
  });

  test('已解析会话的老地址被未启用的 hostId 行认领：会话身份换成那台的 hostId', () async {
    final (SyncRepository repo, InterconnectSyncBackend backend) =
        await resolvedLegacy();

    // 未启用的行不进会话签名，但它的 hostId 让同一凭据的老地址被认领。
    await repo.updateFushiClientUrls(
      (List<FushiClientUrl> rows) => <FushiClientUrl>[
        ...rows,
        const FushiClientUrl(
          url: 'http://127.0.0.2:9',
          token: 'tok',
          hostId: 'H',
          enabled: false,
        ),
      ],
    );
    await _until(() => backend.resolvedHostIdentity, 'H');

    expect(backend.resolvedHostIdentity, 'H');
    expect(await backend.connectedHostIdentity(), 'H');
  });
}
