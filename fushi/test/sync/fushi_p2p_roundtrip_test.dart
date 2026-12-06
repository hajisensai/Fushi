import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi_core/fushi_core.dart';
import '../support/app_host_test_assembly.dart';

/// End-to-end interop for the Fushi P2P path (the Windows-host server ↔
/// Android-client scenario): a REAL [FushiSyncServer] and the REAL
/// [InterconnectSyncBackend] do a full upload → download round-trip over a
/// loopback socket. Exercises the exact protocol both ends use; the only thing
/// it doesn't cover is the emulator's 10.0.2.2 network hop (checked separately).
void main() {
  test(
    'P2P round-trip: client uploads then re-reads progress via the server',
    () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'fushi_p2p_',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      // The server serves <syncDataDir>/sync-data at '/'; it must exist so the
      // client's connection probe (PROPFIND on root) succeeds.
      await Directory('${tempDir.path}/sync-data').create(recursive: true);

      final String token = FushiSyncServer.generateToken();
      final FushiSyncServer server = partialSyncServer(
        syncDataDir: tempDir.path,
        port: 0, // ephemeral
        token: token,
        allowLan: false, // loopback is enough for the host round-trip
      );
      await server.start();
      addTearDown(server.stop);

      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      addTearDown(db.close);
      final SyncRepository repo = SyncRepository(db);
      await repo.setFushiClientUrls(<FushiClientUrl>[
        FushiClientUrl(url: 'http://127.0.0.1:${server.port}'),
      ]);
      await repo.applyManualFushiClientToken(token);

      final InterconnectSyncBackend backend = InterconnectSyncBackend.instance;
      backend.clearCache();
      addTearDown(backend.clearCache);

      // ── Device A: connect + upload ──
      expect(
        await backend.restoreAuth(repo),
        isTrue,
        reason: 'configured client should report authenticated',
      );
      // 互联 client 在 host 的 WebDAV 上只用资产层（命名空间 + JSON / 字节资产）；
      // 书 / 进度走 live 端点，没有书文件夹那一套。
      await backend.findOrCreateRootFolder();
      final String ns = await backend.ensureNamespace('TestNs');
      await backend.putJsonAsset(ns, 'state.json', <String, Object?>{
        'exploredCharCount': 777,
        'progress': 0.42,
      });

      // ── Device B: a fresh session re-resolves and reads it back ──
      backend.clearCache();
      expect(await backend.restoreAuth(repo), isTrue);
      final String ns2 = await backend.ensureNamespace('TestNs');
      final List<AssetEntry> files = await backend.listChildren(ns2);
      expect(
        files.map((AssetEntry f) => f.name),
        contains('state.json'),
        reason: 'the uploaded asset should be visible to another device',
      );
      final AssetEntry? found = await backend.findAsset(ns2, 'state.json');
      expect(found, isNotNull);
      final Object? got = await backend.getJsonAsset(found!.id);
      expect(got, <String, Object?>{
        'exploredCharCount': 777,
        'progress': 0.42,
      });
    },
  );
}
