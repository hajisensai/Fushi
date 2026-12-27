import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi_engine/sync/forwarded_mine_payload.dart';
import 'package:fushi_engine/sync/fushi_remote_api_handlers.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:fushi_anki/fushi_anki.dart';

/// 假挖词 service：捕获转发来的 payload，回预设结果。
class _FakeMining implements FushiRemoteMiningService {
  ForwardedMinePayload? forwarded;
  RemoteMineResult result = const RemoteMineResult(
    result: 'success',
    message: 'ok',
  );

  @override
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(
    String modelName,
  ) async => null;

  @override
  Future<bool> updateNoteTypeStyling(String modelName, String css) async =>
      false;

  @override
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  ) async => false;

  @override
  Future<bool> probeMediaMaintenance() async => false;

  @override
  Future<AnkiMediaDedupReport?> runMediaDedup({bool dryRun = true}) async =>
      null;

  @override
  Future<RemoteMineResult> mineForwarded(ForwardedMinePayload payload) async {
    forwarded = payload;
    return result;
  }

  @override
  Future<RemoteMineResult> mineEntry({
    required Map<String, String> fields,
    required String sentence,
    bool originalSentenceAudioMissed = false,
  }) async => result;

  @override
  Future<RemoteMineResult> mineImmersion(ImmersionMinePayload payload) async =>
      const RemoteMineResult(result: 'success');

  @override
  Future<bool> isDuplicate({
    required String expression,
    required String reading,
  }) async => false;

  @override
  Future<AnkiOpenWordOutcome> openWordInAnki({
    required String expression,
    required String reading,
  }) async => AnkiOpenWordOutcome.failed;
}

void main() {
  group('buildForwardedMineResponse', () {
    test('解析 body → 调 mineForwarded → 摊平 {result,message?,detail?}', () async {
      final _FakeMining m = _FakeMining();
      final Map<String, dynamic> resp = await buildForwardedMineResponse(
        <String, dynamic>{
          'rawPayloadJson': '{"expression":"猫"}',
          'sentence': '猫がいる',
        },
        mining: m,
      );
      expect(m.forwarded!.rawPayloadJson, '{"expression":"猫"}');
      expect(m.forwarded!.sentence, '猫がいる');
      expect(resp['result'], 'success');
      expect(resp['message'], 'ok');
      expect(resp.containsKey('detail'), isFalse);
    });

    test('失败带主机侧分类码（反馈 E52FUMdbR6）', () async {
      final _FakeMining m = _FakeMining()
        ..result = const RemoteMineResult(
          result: 'error',
          message: 'refused',
          errorCode: 'ANKI_CONNECTION_REFUSED',
        );
      final Map<String, dynamic> resp = await buildForwardedMineResponse(
        <String, dynamic>{'rawPayloadJson': '{"expression":"猫"}'},
        mining: m,
      );
      expect(resp['result'], 'error');
      expect(resp['errorCode'], 'ANKI_CONNECTION_REFUSED');
    });

    test('成功的随附字段经主机两条回包原样回到客户端（RemoteMineResult 唯一编解码）', () async {
      const MineOutcome host = MineOutcome.success(
        note: AnkiNoteHandle(collection: 'test', noteId: 7),
        deckName: 'Host deck',
        audioWarning: 'HTTP 404',
        noteTypeFallback: 'Fushi audio',
      );
      final _FakeMining m = _FakeMining()
        ..result = RemoteMineResult.successOf(host);
      for (final Map<String, dynamic> resp in <Map<String, dynamic>>[
        await buildForwardedMineResponse(<String, dynamic>{
          'rawPayloadJson': '{"expression":"猫"}',
        }, mining: m),
        await buildRemoteMineResponse(<String, dynamic>{
          'fields': <String, dynamic>{'expression': '猫'},
        }, mining: m),
      ]) {
        expect(resp['noteTypeFallback'], 'Fushi audio');
        final MineOutcome client = RemoteMineResult.successOutcomeFromJson(
          jsonDecode(jsonEncode(resp)) as Map<String, dynamic>,
          notice: 'n',
        );
        expect(client.result, MineResult.success);
        expect(client.deckName, 'Host deck');
        expect(client.audioWarning, 'HTTP 404');
        expect(client.noteTypeFallback, 'Fushi audio');
        expect(client.notice, 'n');
        // 主机的 note id 对客户端没有意义，不上 wire。
        expect(client.note?.noteId, isNull);
      }
    });

    test('rawPayloadJson 缺失 → FormatException（调用方转 400）', () {
      expect(
        () => buildForwardedMineResponse(<String, dynamic>{
          'sentence': 'x',
        }, mining: _FakeMining()),
        throwsFormatException,
      );
    });
  });
}
