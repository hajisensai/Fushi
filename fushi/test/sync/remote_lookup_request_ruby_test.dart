import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/fushi_remote_lookup_client.dart';
import 'package:fushi/src/sync/interconnect_peer_addresses.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 远程查词带上**原文自带振假名**（wire 字段 `ruby`，`[{s, e, r}]`，以 term 为坐标系，
/// 可选）：浏览器扩展 / 互联客户端把来源 `<ruby>` 的读音交给 host，host 让引擎把读音
/// 吻合的同长度候选排前面。
///
/// 请求体 → 查询（[LookupQuery.rubySpans]）这一段由
/// `packages/fushi_engine/test/sync/remote_lookup_dictionary_config_test.dart` 守；
/// 本文件守字段解析与客户端发什么。
const List<Map<String, Object>> _wireRuby = <Map<String, Object>>[
  <String, Object>{'s': 0, 'e': 1, 'r': 'せわ'},
];
const List<FushiRubySpan> _ruby = <FushiRubySpan>[
  FushiRubySpan(start: 0, end: 1, reading: 'せわ'),
];

void main() {
  // V-B4：明文地址拿凭据前要当场 ping 核对 hostId；这些用例的对端是 MockClient，
  // 把身份核对视为通过。
  setUp(() {
    resetInterconnectRaceCache();
    debugInterconnectAddressProbeOverride =
        (FushiClientUrl candidate, String? hostId) async => true;
  });
  tearDown(() {
    debugInterconnectAddressProbeOverride = null;
    resetInterconnectRaceCache();
  });
  group('remoteLookupRubySpansOf', () {
    test('读 `[{s, e, r}]`，畸形项丢弃', () {
      expect(
        remoteLookupRubySpansOf(<String, dynamic>{
          'ruby': <Object?>[
            <String, Object?>{'s': 0, 'e': 1, 'r': ' せわ '},
            <String, Object?>{'s': 2, 'e': 2, 'r': 'x'},
            <String, Object?>{'s': 0, 'e': 1},
            'junk',
          ],
        }),
        _ruby,
      );
    });
    test('缺省 / 非数组 ⇒ 空', () {
      expect(remoteLookupRubySpansOf(<String, dynamic>{}), isEmpty);
      expect(remoteLookupRubySpansOf(<String, dynamic>{'ruby': 'x'}), isEmpty);
    });
  });

  group('FushiRemoteLookupClient.searchDictionary 发出 ruby', () {
    const FushiClientUrl host = FushiClientUrl(
      url: 'http://desk:8765',
      hostId: 'desk',
      token: 'desk-token',
    );
    late FushiDatabase db;
    late SyncRepository repo;

    setUp(() async {
      db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
      repo = SyncRepository(db);
      await repo.setFushiClientUrls(<FushiClientUrl>[host]);
    });
    tearDown(() async => db.close());

    Future<Map<String, dynamic>> sentBody(List<FushiRubySpan> ruby) async {
      Map<String, dynamic>? body;
      final FushiRemoteLookupClient client = FushiRemoteLookupClient(
        repo: repo,
        onlyCandidate: host,
        httpClient: MockClient((http.Request request) async {
          body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(<String, dynamic>{
                'type': 'dictionaryResult',
                'result': null,
              }),
            ),
            200,
            headers: const <String, String>{
              'content-type': 'application/json; charset=utf-8',
            },
          );
        }),
      );
      await client.searchDictionary(
        term: '忙しい',
        wildcards: false,
        maximumTerms: 5,
        rubySpans: ruby,
      );
      return body!;
    }

    test('非空 ⇒ body 带 ruby（wire 形态，可被 host 原样解析回来）', () async {
      final Map<String, dynamic> body = await sentBody(_ruby);
      expect(body[kRemoteLookupRubyField], _wireRuby);
      expect(remoteLookupRubySpansOf(body), _ruby);
      expect(body['term'], '忙しい');
    });

    test('空 ⇒ 不发该字段（与旧客户端请求体逐字相同）', () async {
      expect(
        (await sentBody(
          const <FushiRubySpan>[],
        )).containsKey(kRemoteLookupRubyField),
        isFalse,
      );
    });
  });
}
