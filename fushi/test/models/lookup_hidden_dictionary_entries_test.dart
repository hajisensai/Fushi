import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

/// BUG-2997 守卫：被用户关掉（隐藏）的词典在词条与弹窗 JSON 两条出口上必须同口径。
///
/// 此前两条出口各有一个构建器、各自过滤：只有弹窗那个过滤时，一个只命中隐藏词典的
/// 词，宿主按 `entries.isNotEmpty` 判「有结果」去等 WebView 渲染，页面拿到的弹窗 JSON
/// 却是 `[]`，于是画出页面自己的「No results」并按最大宽高铺成一大块空面板。
///
/// 现在两条出口是同一份 [LookupDocument] 的投影，口径不可能分叉。可见性的执行点：
/// * 本机新查询：引擎排除集（截断前生效，见 `excluded_dictionaries_native_test.dart`）；
/// * 不经引擎的结果（查词历史、对端没按请求方选择查的结果）：
///   [LookupDocument.withoutDictionaries]——本文件守这一处；宿主各出口都过它，见
///   `test/lookup/dictionary_visibility_single_filter_test.dart`。
void main() {
  DictionaryEntry entry({
    required String word,
    required String reading,
    required String dictionary,
  }) => DictionaryEntry(
    dictionaryName: dictionary,
    word: word,
    reading: reading,
    meaning: jsonEncode('$dictionary の $word'),
    extra: jsonEncode(<String, Object?>{
      'definitionTags': '',
      'termTags': '',
      'matched': word,
      'deinflected': word,
      'deinflectionTrace': <Object?>[],
      'frequencies': <Object?>[],
      'pitches': <Object?>[],
    }),
  );

  test('只命中隐藏词典的词：词条与弹窗 JSON 同为空', () {
    final LookupDocument document = LookupDocument.fromEntries(
      <DictionaryEntry>[entry(word: '永遠', reading: 'えいえん', dictionary: '隐藏词典')],
      bestLength: 2,
    ).withoutDictionaries(hidden: const <String>{'隐藏词典'});

    expect(jsonDecode(document.toPopupJson()), isEmpty);
    expect(
      document.entries,
      isEmpty,
      reason: '词条与弹窗 JSON 是同一份文档的投影：宿主据词条判有无结果',
    );
    expect(document.headwords, isEmpty);
    expect(document.headwordCount, 0);
  });

  test('只剩隐藏词典释义的词头整个不出现，可见词典的释义照常保留', () {
    final LookupDocument document =
        LookupDocument.fromEntries(<DictionaryEntry>[
          entry(word: '永遠', reading: 'えいえん', dictionary: '隐藏词典'),
          entry(word: '永遠', reading: 'とわ', dictionary: '大辞林'),
          entry(word: '永遠', reading: 'とわ', dictionary: '隐藏词典'),
        ]).withoutDictionaries(hidden: const <String>{'隐藏词典'});

    expect(
      document.entries
          .map((DictionaryEntry e) => '${e.reading}/${e.dictionaryName}')
          .toList(),
      <String>['とわ/大辞林'],
    );
    final List<dynamic> popup =
        jsonDecode(document.toPopupJson()) as List<dynamic>;
    expect(popup, hasLength(1));
    expect((popup.single as Map<String, dynamic>)['reading'], 'とわ');
    expect(document.headwordCount, 1);
  });

  test('没有要摘的词典时词条原样（同一个列表实例）', () {
    final List<DictionaryEntry> entries = <DictionaryEntry>[
      entry(word: '永遠', reading: 'えいえん', dictionary: '隐藏词典'),
    ];
    final LookupDocument document = LookupDocument.fromEntries(entries);
    expect(identical(document.entries, entries), isTrue);
    expect(
      identical(
        document.withoutDictionaries(hidden: const <String>{}),
        document,
      ),
      isTrue,
    );
    expect(
      identical(
        document.withoutDictionaries(hidden: const <String>{'别的词典'}),
        document,
      ),
      isTrue,
      reason: '没有任何释义点名在排除集里：不分配、不重建',
    );
  });
}
