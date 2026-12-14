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

  test(
    '词条 / 汉字条目字段级坏数据：同样是 null（FormatException 一种失败形态），就地与后台 isolate 都是',
    () async {
      final List<Map<String, Object?>> broken = <Map<String, Object?>>[
        // 词条对象里字段类型不对。
        <String, Object?>{
          'searchTerm': '猫',
          'entries': <Object?>[
            <String, Object?>{'word': 5},
          ],
        },
        // 词条是字符串，但不是 JSON 对象。
        <String, Object?>{
          'searchTerm': '猫',
          'entries': <Object?>['5'],
        },
        // 词条字符串里的字段类型不对。
        <String, Object?>{
          'searchTerm': '猫',
          'entries': <Object?>[
            jsonEncode(<String, Object?>{
              'reading': <int>[1],
            }),
          ],
        },
        // 结果自己的标量字段类型不对（`truncated` 不能被当成 false）。
        <String, Object?>{'searchTerm': '猫', 'truncated': 'yes'},
        <String, Object?>{'searchTerm': '猫', 'truncated': 1},
        <String, Object?>{'searchTerm': 5},
        // 汉字条目字段类型不对。
        <String, Object?>{
          'searchTerm': '猫',
          'kanjiResults': <Object?>[
            <String, Object?>{'strokes': 'x'},
          ],
        },
        <String, Object?>{
          'searchTerm': '猫',
          'kanjiResults': <Object?>[
            <String, Object?>{
              'meanings': <Object?>[1],
            },
          ],
        },
        <String, Object?>{
          'searchTerm': '猫',
          'kanjiResults': <Object?>[
            <String, Object?>{
              'stats': <String, Object?>{
                'jlpt': <int>[1],
              },
            },
          ],
        },
      ];
      for (final Map<String, Object?> resultJson in broken) {
        final Uint8List bytes = body(<String, Object?>{
          'type': 'dictionaryResult',
          'result': resultJson,
        });
        expect(
          await decodeRemoteDictionaryLookupReply(bytes),
          isNull,
          reason: '$resultJson',
        );
        expect(
          await decodeRemoteDictionaryLookupReply(bytes, isolateThreshold: 0),
          isNull,
          reason: '后台 isolate：$resultJson',
        );
        expect(
          () => DictionarySearchResult.fromMap(resultJson),
          throwsFormatException,
          reason: 'fromMap：$resultJson',
        );
      }
    },
  );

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
