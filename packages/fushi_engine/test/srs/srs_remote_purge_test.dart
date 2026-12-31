// 远程永久删除「已删除的笔记」（拍板 design-srs-remote-purge 选 c）：默认拒绝；只有主机主人逐台授权过的「我的设备」
// 放行；每次请求现查；通用操作表里照旧没有这个入口。
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart' show srsLapisFieldId;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_purge.dart' show kSrsPurgeChunk;
import 'package:fushi_engine/srs/srs_remote_generation.dart';
import 'package:fushi_engine/srs/srs_remote_store.dart';
import 'package:fushi_engine/srs/srs_remote_store_routes.dart';
import 'package:fushi_engine/sync/fushi_sync_server.dart';
import 'package:fushi_engine/sync/interconnect_host_runtime.dart';
import 'package:fushi_engine/sync/interconnect_owner_devices.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:test/test.dart';

import 'support/srs_bulk_fixture.dart';
import 'support/srs_remote_wire.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late SrsDbStore s;
  late FushiDatabase db;
  late InterconnectOwnerDeviceStore devices;
  late SrsRemoteStoreService service;

  Future<void> pair(
    String peer,
    String token, {
    bool owner = true,
    String? key = 'key',
  }) async {
    await db.upsertPairedPeer(
      FushiPairedPeersCompanion.insert(
        peerId: peer,
        token: token,
        pairedAtMs: 1,
      ),
    );
    await devices.recordPairing(
      FushiPairedPeerRegistration(
        peerId: peer,
        token: token,
        deviceName: peer,
        remoteAddress: null,
        ownerDevice: owner,
        deviceKeyFingerprint: key,
      ),
    );
  }

  setUp(() async {
    s = (await BulkFixture.open(notes: 0)).store;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    devices = InterconnectOwnerDeviceStore(db);
    service = SrsRemoteStoreService(
      readStore: () async => s,
      readMedia: (String _) async => null as Uint8List?,
      mayPurge: devices.isSrsPurgePeerToken,
    );
    await pair('phone', 'tok-phone');
    await pair('tablet', 'tok-tablet');
  });

  Future<String> add(String word, {bool deleted = true}) async {
    final String id = await s.createNote(
      noteTypeId: s.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kBulkUid, 'Expression'): word,
      },
    );
    if (deleted) await s.deleteNote(id);
    return id;
  }

  Future<Set<String>> listed() async => <String>{
    for (final e in (await s.trash()).entries) e.noteId,
  };

  Future<(int, Map<String, Object?>)> request(
    String method,
    String token, [
    Map<String, Object?>? body,
    SrsRemoteStoreService? on,
  ]) async {
    final shelf.Response r = await handleSrsRemotePurgeRequest(
      on ?? service,
      shelf.Request(
        method,
        Uri.parse('http://host$kSrsRemotePurgePath'),
        body: body == null ? null : jsonEncode(body),
      ),
      peerToken: token,
    );
    return (
      r.statusCode,
      (jsonDecode(await r.readAsString()) as Map).cast<String, Object?>(),
    );
  }

  Future<(int, Map<String, Object?>)> purge(
    String token,
    List<String> notes, {
    SrsRemoteStoreService? on,
    String? collection,
  }) => request(
    'POST',
    token,
    srsRemoteCallBody(<String, Object?>{
      'profile': kBulkUid,
      'col': collection ?? s.sync2Collection,
      'notes': notes,
    }),
    on,
  );

  Future<bool> allowed(String token) async =>
      (await request('GET', token)).$2['allowed']! as bool;

  test('默认拒绝：「我的设备」没单独授权、宿主没接授权，都清不了', () async {
    final String cat = await add('猫');
    expect(await allowed('tok-phone'), isFalse);
    final (int, Map<String, Object?>) r = await purge('tok-phone', <String>[
      cat,
    ]);
    expect(r.$1, 403);
    expect(r.$2, <String, Object?>{
      'error': SrsRemoteStoreError.purgeNotGranted,
    });
    final SrsRemoteStoreService bare = SrsRemoteStoreService(
      readStore: () async => s,
      readMedia: (String _) async => null as Uint8List?,
    );
    await devices.setSrsPurgePeer('phone', true);
    expect((await purge('tok-phone', <String>[cat], on: bare)).$1, 403);
    expect(await listed(), <String>{cat});
  });

  test('授权只给那一台；只清「已删除的笔记」里的；重发不出错', () async {
    final String cat = await add('猫');
    final String alive = await add('犬', deleted: false);
    expect(await devices.setSrsPurgePeer('phone', true), isTrue);
    expect(await allowed('tok-phone'), isTrue);
    expect(await allowed('tok-tablet'), isFalse);
    expect((await purge('tok-tablet', <String>[cat])).$1, 403);
    expect((await purge('tok-nobody', <String>[cat])).$1, 403);
    expect(await listed(), <String>{cat});

    final (int, Map<String, Object?>) r = await purge('tok-phone', <String>[
      cat,
      alive,
    ]);
    expect(r.$1, 200);
    expect(r.$2, <String, Object?>{'purged': 1, 'keptLibraries': 0});
    expect(await listed(), isEmpty);
    expect((await s.note(alive))!.deletedAt, isNull);
    expect((await purge('tok-phone', <String>[cat])).$2['purged'], 0);
  });

  test('收回、取消「我的设备」、吊销、重新配对、换了设备钥匙：下一次请求就拒绝', () async {
    final String cat = await add('猫');
    Future<void> grantThen(
      String reason,
      Future<String> Function() revoke,
    ) async {
      expect(await devices.setSrsPurgePeer('phone', true), isTrue);
      expect(await allowed('tok-phone'), isTrue, reason: reason);
      final String token = await revoke();
      expect(await allowed(token), isFalse, reason: reason);
      expect((await purge(token, <String>[cat])).$1, 403, reason: reason);
      await pair('phone', 'tok-phone');
      expect(await allowed('tok-phone'), isFalse, reason: '$reason：重新配对不沿用');
    }

    await grantThen('收回', () async {
      expect(await devices.setSrsPurgePeer('phone', false), isFalse);
      return 'tok-phone';
    });
    await grantThen('取消「我的设备」', () async {
      await devices.setOwnerDevicePeer('phone', false);
      await devices.setOwnerDevicePeer('phone', true);
      return 'tok-phone';
    });
    await grantThen('吊销', () async {
      expect(await revokeInterconnectPairedPeer(db, 'phone'), isTrue);
      return 'tok-phone';
    });
    await grantThen('重新配对', () async {
      await pair('phone', 'tok-new');
      return 'tok-new';
    });
    await grantThen('设备钥匙换了', () async {
      await devices.setDeviceKeyFingerprint('phone', 'other');
      return 'tok-phone';
    });
    expect(await listed(), <String>{cat});
  });

  test('不是「我的设备」、没证明过设备钥匙的授不上', () async {
    await pair('friend', 'tok-friend', owner: false);
    await pair('old', 'tok-old', key: null);
    for (final String id in <String>['friend', 'old', 'nobody']) {
      expect(await devices.setSrsPurgePeer(id, true), isFalse, reason: id);
    }
    expect(await db.getPref(kInterconnectSrsPurgePeersPref), isNull);
  });

  test('有授权也只有这条专用端点：通用操作表不认、集合不对不清、请求不合契约 400', () async {
    final String cat = await add('猫');
    await devices.setSrsPurgePeer('phone', true);
    for (final String op in <String>['purge', 'purgeTrash', 'trashPurge']) {
      final (int status, Map<String, Object?> body) = await srsRemoteCall(
        service,
        op,
        profile: kBulkUid,
        request: 'r-$op',
        args: <String, Object?>{
          'notes': <String>[cat],
        },
      );
      expect(status, 404, reason: op);
      expect(body['error'], SrsRemoteStoreError.unknownOp);
    }
    expect(
      (await purge('tok-phone', <String>[cat], collection: 'other')).$1,
      409,
    );
    expect((await purge('tok-phone', const <String>[])).$1, 400);
    expect(
      (await purge('tok-phone', <String>[
        for (int i = 0; i <= kSrsPurgeChunk; i++) 'n$i',
      ])).$1,
      400,
    );
    expect(
      (await request('POST', 'tok-phone', <String, Object?>{
        'notes': <String>[cat],
      })).$1,
      426,
      reason: '没带线格式代号',
    );
    expect(await listed(), <String>{cat});
  });
}
