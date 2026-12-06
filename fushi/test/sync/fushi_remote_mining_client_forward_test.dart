import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/fushi_remote_mining_client.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/forwarded_mine_payload.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/refuse_connect_client.dart';

/// `mineForward` 的失败分类：null 在契约里只表示「确定没送到」——调用方
/// （RemoteMiningAnkiRepository → 待发制卡队列）据此把卡入队重发。主机可能已经落卡
/// 的情形必须抛 [RemoteMineOutcomeUnknown]，否则重发会造出重复卡。
Future<FushiRemoteMiningClient> _client(
  FushiDatabase db,
  Future<http.Response> Function(http.Request) handler,
) => _clientOver(db, MockClient(handler));

Future<FushiRemoteMiningClient> _clientOver(
  FushiDatabase db,
  http.Client httpClient,
) async {
  final SyncRepository repo = SyncRepository(db);
  await repo.setFushiClientUrls(const <FushiClientUrl>[
    FushiClientUrl(url: 'http://host:8765'),
  ]);
  await repo.applyManualFushiClientToken('tok');
  return FushiRemoteMiningClient(repo: repo, httpClient: httpClient);
}

const ForwardedMinePayload _payload = ForwardedMinePayload(
  rawPayloadJson: '{"expression":"猫"}',
  sentence: 's',
);

void main() {
  late FushiDatabase db;

  setUp(() {
    db = FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
  });

  tearDown(() => db.close());

  test('主机连不上 → null（可入队重发）', () async {
    // 建连失败时请求体一个字节都没写出（RefuseConnectClient 不读请求体就抛）。
    final FushiRemoteMiningClient client = await _clientOver(
      db,
      RefuseConnectClient(null),
    );
    expect(await client.mineForward(_payload), isNull);
  });

  test('请求体写出后连接断开 → 结果未知，抛 RemoteMineOutcomeUnknown（不可重发）', () async {
    // MockClient 先读完请求体再调处理器：在通道看来请求已发出，host 可能已落卡。
    final FushiRemoteMiningClient client = await _client(
      db,
      (_) async => throw http.ClientException('Connection reset by peer'),
    );
    expect(
      () => client.mineForward(_payload),
      throwsA(isA<RemoteMineOutcomeUnknown>()),
    );
  });

  test('主机回了非 2xx → 结果未知，抛 RemoteMineOutcomeUnknown', () async {
    final FushiRemoteMiningClient client = await _client(
      db,
      (_) async => http.Response('boom', 500),
    );
    expect(
      () => client.mineForward(_payload),
      throwsA(isA<RemoteMineOutcomeUnknown>()),
    );
  });

  test('主机连上了但制卡端点回 404 / 405（不收卡）→ RemoteMineRefused（确定没送到，不是结果未知）', () async {
    for (final int status in <int>[404, 405]) {
      final FushiRemoteMiningClient client = await _client(
        db,
        (_) async => http.Response('Mining off', status),
      );
      await expectLater(
        client.mineForward(_payload),
        throwsA(isA<RemoteMineRefused>()),
        reason: '$status',
      );
    }
  });

  test('主机给出结果 → 原样返回', () async {
    final FushiRemoteMiningClient client = await _client(
      db,
      (_) async => http.Response(
        jsonEncode(<String, dynamic>{'result': 'success'}),
        200,
      ),
    );
    expect((await client.mineForward(_payload))?['result'], 'success');
  });
}
