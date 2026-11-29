import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/remote_lookup_reply.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart'
    show kRemoteLookupDictionaryConfigAppliedField;

/// `/api/lookup/dictionary` 回包的唯一解码点：整段字节进去、成品出来；达到阈值时整段
/// 在后台 isolate 里解码成形。
void main() {
  DictionarySearchResult result() => DictionarySearchResult(
    searchTerm: '猫',
    entries: <DictionaryEntry>[
      DictionaryEntry(
        dictionaryName: 'JMdict',
        word: '猫',
        reading: 'ねこ',
        meaning: 'cat',
      ),
    ],
  );

  Uint8List body(Map<String, Object?> json) =>
      Uint8List.fromList(utf8.encode(jsonEncode(json)));

  Uint8List reply() => body(<String, Object?>{
    'type': 'dictionaryResult',
    'result': jsonDecode(result().toJson()),
    kRemoteLookupDictionaryConfigAppliedField: true,
    'dictionaryStylesRevision': 'rev-1',
    'dictionaryStyles': <String, Object?>{'JMdict': '.a{}', 'bad': 1},
  });

  void expectShaped(RemoteDictionaryLookupReply? r) {
    expect(r, isNotNull);
    expect(r!.dictionaryConfigApplied, isTrue);
    expect(r.stylesRevision, 'rev-1');
    expect(r.styles, <String, String>{'JMdict': '.a{}'});
    expect(r.result!.searchTerm, '猫');
    expect(
      r.result!.document.headwords.single.glossaries.single.dictionary,
      'JMdict',
      reason: '文档已由词条反建',
    );
  }

  test('小回包就地解码成形', () async {
    expectShaped(await decodeRemoteDictionaryLookupReply(reply()));
  });

  test('达到阈值：整段字节在后台 isolate 里解码，成品与就地解码相同', () async {
    expectShaped(
      await decodeRemoteDictionaryLookupReply(reply(), isolateThreshold: 0),
    );
  });

  test('没有结果的回包：result 为 null，其余字段照读', () async {
    final RemoteDictionaryLookupReply? r =
        await decodeRemoteDictionaryLookupReply(
          body(<String, Object?>{'type': 'noResult'}),
          isolateThreshold: 0,
        );
    expect(r, isNotNull);
    expect(r!.result, isNull);
    expect(r.dictionaryConfigApplied, isFalse);
    expect(r.styles, isNull);
  });

  test('坏数据（非 JSON / 非对象 / 结果结构不对）：null，交给传输层换候选', () async {
    expect(
      await decodeRemoteDictionaryLookupReply(
        Uint8List.fromList(utf8.encode('<html>')),
      ),
      isNull,
    );
    expect(
      await decodeRemoteDictionaryLookupReply(
        Uint8List.fromList(utf8.encode('[1,2]')),
        isolateThreshold: 0,
      ),
      isNull,
    );
    expect(
      await decodeRemoteDictionaryLookupReply(
        body(<String, Object?>{
          'type': 'dictionaryResult',
          'result': <String, Object?>{'searchTerm': 3},
        }),
      ),
      isNull,
    );
  });

  test('DictionarySearchResult.decode：小文本同步、达到阈值走后台 isolate，结果相同', () async {
    final String json = result().toJson();
    final Object sync = DictionarySearchResult.decode(json);
    expect(sync, isA<DictionarySearchResult>());
    final Object async = DictionarySearchResult.decode(
      json,
      isolateThreshold: 0,
    );
    expect(async, isA<Future<DictionarySearchResult>>());
    final DictionarySearchResult decoded =
        await (async as Future<DictionarySearchResult>);
    expect(decoded.toJson(), (sync as DictionarySearchResult).toJson());
  });
}
