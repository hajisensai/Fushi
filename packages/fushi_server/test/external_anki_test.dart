import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/anki_sync/anki_box_landing.dart';
import 'package:fushi_engine/anki_sync/pending_mine_relay.dart';
import 'package:fushi_engine/anki_sync/pending_mine_store.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:fushi_server/src/anki_landing.dart';
import 'package:fushi_server/src/external_anki.dart';
import 'package:fushi_server/src/remote_mining_host.dart';
import 'package:fushi_server/src/server_prefs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 用户电脑上的 AnkiConnect：真 HTTP，只实现转发用得到的动作。
class _FakeAnkiConnect {
  _FakeAnkiConnect(this._server) {
    _server.listen(_handle);
  }

  static Future<_FakeAnkiConnect> start({int port = 0}) async =>
      _FakeAnkiConnect(
        await HttpServer.bind(InternetAddress.loopbackIPv4, port),
      );

  final HttpServer _server;
  final List<Map<String, dynamic>> notes = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> media = <Map<String, dynamic>>[];
  final Set<Object?> keys = <Object?>{};
  final List<String> browsed = <String>[];

  int get port => _server.port;
  String get url => 'http://127.0.0.1:$port';

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final Map<String, dynamic> body =
        jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>;
    keys.add(body['key']);
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(_answer(body)));
    await request.response.close();
  }

  Map<String, Object?> _ok(Object? result) => <String, Object?>{
    'result': result,
    'error': null,
  };

  Map<String, Object?> _answer(Map<String, dynamic> body) {
    final Map<String, dynamic> params =
        (body['params'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    switch (body['action']) {
      case 'version':
        return _ok(6);
      case 'multi':
        return _ok(<Object?>[
          for (final Object? a in params['actions'] as List<Object?>)
            _answer(Map<String, dynamic>.from(a! as Map)),
        ]);
      case 'deckNames':
        return _ok(<String>['Default', 'Mining']);
      case 'deckNamesAndIds':
        return _ok(<String, int>{'Default': 1, 'Mining': 22});
      case 'modelNamesAndIds':
        return _ok(<String, int>{'Vocab': 7});
      case 'modelFieldNames':
        return _ok(<String>['Word', 'Meaning', 'Picture']);
      case 'getActiveProfile':
        return _ok('User 1');
      case 'addNote':
        notes.add(Map<String, dynamic>.from(params['note'] as Map));
        return _ok(notes.length);
      case 'storeMediaFile':
        media.add(params);
        return _ok(params['filename']);
      case 'getMediaFilesNames':
        return _ok(<String>[]);
      case 'canAddNotesWithErrorDetail':
        return _ok(<Object?>[
          for (final Object? n in params['notes'] as List<Object?>)
            <String, Object?>{
              'canAdd': !notes.any(
                (Map<String, dynamic> x) =>
                    (x['fields'] as Map)['Word'] ==
                    (((n! as Map)['fields']) as Map)['Word'],
              ),
              'error': kAnkiConnectDuplicateError,
            },
        ]);
      case 'findNotes':
        return _ok(<int>[for (int i = 1; i <= notes.length; i++) i]);
      case 'guiBrowse':
        browsed.add(params['query'] as String);
        return _ok(<int>[]);
    }
    return <String, Object?>{
      'result': null,
      'error': 'unsupported action ${body['action']}',
    };
  }
}

void main() {
  group('ExternalAnkiAddress', () {
    test('没写协议按 http、没写端口按 8765，写了就用写的', () {
      expect(
        ExternalAnkiAddress.parse('192.168.1.5').url,
        'http://192.168.1.5:8765',
      );
      expect(
        ExternalAnkiAddress.parse(' http://pc.local:9000/ ').url,
        'http://pc.local:9000',
      );
      expect(
        ExternalAnkiAddress.parse('https://anki.example').url,
        'https://anki.example:8765',
      );
      expect(
        ExternalAnkiAddress.parse('https://anki.example:443').url,
        'https://anki.example:443',
      );
      expect(
        ExternalAnkiAddress.parse('http://[fd00::5]:8765').url,
        'http://[fd00::5]:8765',
      );
    });

    test('空、别的协议、带账号 / 路径 / 参数的拒收', () {
      for (final String bad in <String>[
        '',
        'ftp://pc:8765',
        'http://',
        'http://me:pw@pc:8765',
        'http://pc:8765/anki',
        'http://pc:8765/?a=1',
      ]) {
        expect(
          () => ExternalAnkiAddress.parse(bad),
          throwsFormatException,
          reason: bad,
        );
      }
    });
  });

  group('落地', () {
    late Directory tmp;
    late FushiDatabase db;
    late ServerPrefs prefs;
    late ServerAnkiLanding anki;
    late _FakeAnkiConnect pc;

    /// 没带 fushi-anki-sync 的服务端：外部 Anki 不靠它。
    ServerAnkiLanding build() => ServerAnkiLanding(
      prefs: prefs,
      db: db,
      support: Directory(p.join(tmp.path, 'support')),
      syncData: Directory(p.join(tmp.path, 'interconnect')),
      deviceId: 'srv',
      deviceName: 'NAS',
      resolveHelper: false,
    );

    Future<AnkiFetchResult?> connect({String? apiKey}) =>
        anki.configureExternal(
          address: ExternalAnkiAddress.parse(pc.url),
          apiKey: apiKey,
          enabled: true,
        );

    Future<void> chooseMining() => anki.saveSettings(
      anki.settings.copyWith(
        selectedDeckId: 22,
        selectedDeckName: 'Mining',
        fieldMappings: <String, String>{
          'Word': '{expression}',
          'Meaning': '{sentence}',
          'Picture': '{book-cover}',
        },
      ),
    );

    Future<MineOutcome> mine(String word, {String? cover}) => anki.mineCard(
      jsonEncode(<String, String>{'expression': word}),
      AnkiMiningContext(sentence: '$word の文', coverPath: cover),
    );

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('server_external_anki_');
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      prefs = await ServerPrefs.open(db);
      pc = await _FakeAnkiConnect.start();
      anki = build();
    });

    tearDown(() async {
      await anki.stop();
      await pc.close();
      await db.close();
      tmp.deleteSync(recursive: true);
    });

    test('填地址即连：拉到牌组与笔记类型，卡写进那台电脑，图片传的是字节', () async {
      expect(anki.acceptsCards, isFalse);
      expect(await connect(apiKey: 'secret'), isA<AnkiFetchSuccess>());
      expect(anki.acceptsCards, isTrue);
      expect(anki.settings.availableDecks.map((AnkiDeck d) => d.name), <String>[
        'Default',
        'Mining',
      ]);
      await chooseMining();
      expect(await anki.miningConfigured(), isTrue);

      final File cover = File(p.join(tmp.path, 'c.png'))
        ..writeAsBytesSync(<int>[1, 2, 3]);
      final MineOutcome outcome = await mine('猫', cover: cover.path);
      expect(outcome.result, MineResult.success, reason: outcome.errorDetail);
      expect(outcome.deckName, 'Mining');
      expect(pc.notes.single['deckName'], 'Mining');
      expect((pc.notes.single['fields'] as Map)['Word'], '猫');
      // 地址是回环也不当同一台机器：可能是隧道，那边读不到服务端的文件。
      expect(pc.media.single['data'], base64Encode(<int>[1, 2, 3]));
      expect(pc.media.single.containsKey('path'), isFalse);
      expect(pc.keys, <Object?>{'secret'});

      expect(await anki.isDuplicate('猫', ''), isTrue);
      expect(await anki.isDuplicate('犬', ''), isFalse);
      expect(await anki.openWord('猫', ''), AnkiOpenWordOutcome.opened);
      expect(pc.browsed, hasLength(1));
    });

    test('互联制卡：开关即时改变有没有地方落 Anki 卡，默认落点标明是外部的', () async {
      final ServerRemoteMiningService mining =
          ServerRemoteMiningService.forLanding(anki);
      await connect();
      await chooseMining();
      final RemoteMineResult result = await mining.mineEntry(
        fields: <String, String>{'expression': '鳥'},
        sentence: '鳥がいる',
      );
      expect(result.result, MineResult.success.name);
      expect(pc.notes, hasLength(1));
    });

    test('电脑关着：互联制卡回可重试的失败；待发队列的卡留着，开机后落下', () async {
      await connect();
      await chooseMining();
      final int port = pc.port;
      await pc.close();

      final MineOutcome refused = await mine('雨');
      expect(refused.errorCode, AnkiErrorCode.connectionRefused);
      final RemoteMineResult wire = serverRemoteMineResult(refused);
      expect(wire.errorKind, RemoteMineErrorKind.transient);
      expect(
        wire.message,
        ankiConnectionReason(AnkiErrorCode.connectionRefused),
      );

      final Directory ns = Directory(
        p.join(
          tmp.path,
          'interconnect',
          'sync-data',
          'fushi-data',
          PendingMineRelay.namespace,
        ),
      )..createSync(recursive: true);
      File(p.join(ns.path, 'card1.json')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'id': 'card1',
          'createdAt': 1,
          'expression': '雪',
          'reading': '',
          'originDeviceId': 'phone',
          'payload': <String, Object?>{
            'rawPayloadJson': jsonEncode(<String, String>{'expression': '雪'}),
            'sentence': '雪が降る',
          },
        }),
      );
      await prefs.setPref(ServerAnkiLanding.landingKey, 1000);
      final AnkiBoxLandingReport? off = await anki.runNow();
      expect(off?.received, 1);
      expect(off?.waiting, 1);
      expect(off?.failed, 0);
      expect((await anki.store.all()).single.status, PendingMineStatus.pending);

      pc = await _FakeAnkiConnect.start(port: port);
      final AnkiBoxLandingReport? on = await anki.runNow();
      expect(on?.delivered, 1);
      expect((pc.notes.single['fields'] as Map)['Word'], '雪');
    });

    test('设置重启后还在；关掉回到同步账号那份，两边设置不混', () async {
      await connect(apiKey: 'k');
      await chooseMining();
      await anki.stop();
      anki = build();
      expect(anki.external.enabled, isTrue);
      expect(anki.external.address?.url, pc.url);
      expect(anki.settings.selectedDeckName, 'Mining');

      await anki.configureExternal(enabled: false);
      expect(anki.acceptsCards, isFalse);
      expect(anki.settings.selectedDeckName, isNull);
      expect(anki.external.settings.selectedDeckName, 'Mining');
    });

    test('换主机清掉旧密钥；同一主机改端口、只改开关都留着', () async {
      final ServerExternalAnki ext = anki.external;
      await ext.configure(
        address: ExternalAnkiAddress.parse('http://pc-a:8765'),
        apiKey: 'k',
      );
      await ext.configure(
        address: ExternalAnkiAddress.parse('http://pc-a:9000'),
      );
      await ext.configure(enabled: true);
      expect(ext.apiKeySet, isTrue);
      await ext.configure(
        address: ExternalAnkiAddress.parse('http://pc-b:8765'),
      );
      expect(ext.apiKeySet, isFalse);
      await ext.configure(apiKey: 'k2');
      expect(ext.settings.ankiConnectApiKey, 'k2');
      await ext.configure(apiKey: '');
      expect(ext.apiKeySet, isFalse);
    });

    test('还没填地址就打开：拒收', () async {
      await expectLater(
        anki.configureExternal(enabled: true),
        throwsFormatException,
      );
      expect(anki.external.enabled, isFalse);
    });
  });
}
