import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:analyzer/dart/ast/ast.dart' show Expression;

import '../helpers/dart_decl_ast.dart';

/// BUG-1307 守卫：交给 C++ 引擎的结果上限必须**等于**本次真正要消费的词头预算
/// （`effectiveMaxTerms`），不得再是硬编码常量。
///
/// 为什么这是性能根因：`native/fushidicts/fushidicts_src/lookup.cpp` 里
/// `partial_sort` + `resize(max_results)` **之后**才对存活结果逐条
/// `materialize()`（zstd 解压 glossary，每条落在 `blobs.bin` 的一个随机偏移上，
/// 冷页下 180-234us/条）。传 200 而只消费 10，等于在整条链路最贵的按需分页段上
/// 白解压 20 倍。
///
/// 本文件三组断言各守一件事：
/// 1. **输出不变性**：把结果集截到词头预算长度，`buildLookupDocument` 的
///    投影（`entries` / `popupJson`，含 `bestLength`）逐字不变——这是「可以
///    降上限」的全部依据。
/// 2. **load-more 不被缓存击穿**：引擎原始结果缓存的键必须带上限。
/// 3. **接线守卫**：`app_model.dart` 真的把 `effectiveMaxTerms` 传给了引擎
///    （经后台查词请求 `FushiLookupRequest.maxResults`），且后台查词 isolate 的
///    FFI 缓存读写走的是带同一个上限的键。
void main() {
  FushiLookupResult makeResult({
    required String matched,
    required String expression,
    required String reading,
    required List<String> dictNames,
  }) {
    return FushiLookupResult(
      matched: matched,
      deinflected: expression,
      trace: const <FushiTransformGroup>[],
      preprocessorSteps: 0,
      term: FushiTermResult(
        expression: expression,
        reading: reading,
        rules: '',
        // 引擎侧 query_raw 的 `glossaries.push_back` 无条件执行：每个返回的 term
        // 至少带一条 glossary。fixture 必须尊重这个前提，否则守的不是真实契约。
        glossaries: <FushiGlossaryEntry>[
          for (final String d in dictNames)
            FushiGlossaryEntry(
              dictName: d,
              glossary: jsonEncode('$expression の意味（$d）'),
              definitionTags: '',
              termTags: '',
            ),
        ],
        frequencies: const <FushiFrequencyEntry>[],
        pitches: const <FushiPitchEntry>[],
      ),
    );
  }

  /// 模拟引擎按 `max_results` 排序后截断：`matched` 长者在前（partial_sort 的
  /// 首要比较键），故 fixture 本身按 matched 码点长度降序构造。
  List<FushiLookupResult> engineResults({required int count}) {
    return <FushiLookupResult>[
      for (int i = 0; i < count; i++)
        makeResult(
          // 全部是同一个查询串「図書館建設計画案」的前缀——scan_candidates 只产出
          // 前缀，这正是 bestLength 不变的依据。
          matched: '図書館建設計画案'.substring(0, 8 - (i ~/ 3).clamp(0, 7)),
          expression: '語$i',
          reading: 'ご$i',
          dictNames: <String>['辞書A', '辞書B'],
        ),
    ];
  }

  group('BUG-1307 ① 降上限后输出逐字不变', () {
    for (final int maxTerms in <int>[1, 3, 10, 25]) {
      test('maxTerms=$maxTerms：200 条 vs 截到 $maxTerms 条，entries 完全一致', () {
        final List<FushiLookupResult> full = engineResults(count: 200);
        final List<FushiLookupResult> capped = full.take(maxTerms).toList();

        final DictionarySearchResult fromFull =
            DictionarySearchResult.ofDocument(
              searchTerm: '図書館',
              document: buildLookupDocument(
                results: full,
                maximumTerms: maxTerms,
              ),
            );
        final DictionarySearchResult fromCapped =
            DictionarySearchResult.ofDocument(
              searchTerm: '図書館',
              document: buildLookupDocument(
                results: capped,
                maximumTerms: maxTerms,
              ),
            );

        expect(
          fromCapped.entries.length,
          fromFull.entries.length,
          reason: '条目数必须不变',
        );
        for (int i = 0; i < fromFull.entries.length; i++) {
          expect(
            fromCapped.entries[i].dictionaryName,
            fromFull.entries[i].dictionaryName,
          );
          expect(fromCapped.entries[i].word, fromFull.entries[i].word);
          expect(fromCapped.entries[i].reading, fromFull.entries[i].reading);
          expect(fromCapped.entries[i].meaning, fromFull.entries[i].meaning);
        }
        // bestLength 是用户可见的整词高亮长度（global_lookup_controller）。
        expect(
          fromCapped.bestLength,
          fromFull.bestLength,
          reason: 'bestLength 变了会让横幅高亮跨度变化',
        );
      });

      test('maxTerms=$maxTerms：popupJson 逐字节一致', () {
        final List<FushiLookupResult> full = engineResults(count: 200);
        expect(
          buildLookupDocument(
            results: full.take(maxTerms).toList(),
            maximumTerms: maxTerms,
          ).toPopupJson(),
          buildLookupDocument(
            results: full,
            maximumTerms: maxTerms,
          ).toPopupJson(),
        );
      });
    }

    test('每个 term 至少一条 glossary ⇒ N 个结果必凑够 N 条词头预算', () {
      // 这是「上限可以从结果数降到词头数」的核心前提：预算先于结果数耗尽。
      //
      // BUG-1472 后断言的单位改回**词头**。fixture 每个词头带 2 本词典的注释，
      // 旧断言 `entries.length == 10` 其实是在断言 5 个词头——正是那条 bug 的本体
      // （引擎按词头发 10 条，Dart 只消费得下 5 条，另 5 条白解压且用户看不到）。
      // 现在 10 个结果 ↔ 10 条词头预算恰好对齐，BUG-1307 的前提比以前更紧。
      final DictionarySearchResult r = DictionarySearchResult.ofDocument(
        searchTerm: '図書館',
        document: buildLookupDocument(
          results: engineResults(count: 10),
          maximumTerms: 10,
        ),
      );
      final Set<String> headwords = r.entries
          .map((DictionaryEntry e) => '${e.word}\n${e.reading}')
          .toSet();
      expect(headwords.length, 10);
      expect(r.truncated, isFalse);
    });
  });

  group('BUG-1307 ② FFI 结果缓存键必须带上限（load-more 回归守卫）', () {
    test('同词不同上限 ⇒ 不同键', () {
      expect(
        buildFfiLookupCacheKey(term: '図書館', maxResults: 10),
        isNot(buildFfiLookupCacheKey(term: '図書館', maxResults: 20)),
      );
    });

    test('键格式 len:term/maxResults，term.length 用 UTF-16 code units', () {
      expect(buildFfiLookupCacheKey(term: '図書館', maxResults: 10), '3:図書館/10');
      expect(
        buildFfiLookupCacheKey(term: '\u{2000B}', maxResults: 1),
        '2:\u{2000B}/1',
      );
    });

    test('键按引擎扫描窗口（前 17 码点）取，窗口外的余文不进键', () {
      // 阅读器传的是「光标到句尾」的整段余文：同一位置、句尾不同的两次查词，引擎
      // 结果完全相同（lookup.cpp 只看 scan_window + 窗口后一个码点）。
      const String head = '一二三四五六七八九十壱弐参四伍六七';
      expect(head.runes.length, 17);
      expect(
        buildFfiLookupCacheKey(term: '$head八九', maxResults: 10),
        buildFfiLookupCacheKey(term: '$head十', maxResults: 10),
      );
      expect(
        buildFfiLookupCacheKey(term: '$head八九', maxResults: 10),
        isNot(
          buildFfiLookupCacheKey(
            term: '${head.substring(0, 16)}X',
            maxResults: 10,
          ),
        ),
        reason: '窗口内（含第 17 个码点）任何差异都必须进键',
      );
    });

    test('load-more 的新上限不会命中首查的短结果集', () {
      // 首查 10 → load-more 20（base_source_page.loadMoreForLayer 的 newMax）。
      final Map<String, List<FushiLookupResult>> cache =
          <String, List<FushiLookupResult>>{};
      cache[buildFfiLookupCacheKey(term: '図書館', maxResults: 10)] =
          engineResults(count: 10);
      expect(
        cache[buildFfiLookupCacheKey(term: '図書館', maxResults: 20)],
        isNull,
        reason: '若命中，load-more 拿不到新条目、allLoaded 会提前为 true',
      );
    });
  });

  group('BUG-1307 ③ 接线守卫：app_model 真的把词头预算传给引擎', () {
    late String source;
    late String worker;
    late String pipeline;

    setUpAll(() {
      // 本机查词入口在查词服务，替对端的窄快路径在互联域装配的远端查词服务。
      source = <String>[
        'lib/src/models/dictionary_lookup_service.dart',
        'lib/src/sync/sync_host_assembly/host_remote_lookup_service.part.dart',
      ].map((String path) => File(path).readAsStringSync()).join('\n');
      // 原生 lookup 与原始结果缓存现在都在后台查词 isolate 里。
      final File w = File(
        '../packages/fushi_dictionary/lib/src/engine/background_lookup.dart',
      );
      expect(w.existsSync(), isTrue, reason: '守卫目标文件必须存在：${w.path}');
      worker = w.readAsStringSync();
      // 引擎请求只在共用的本机查词管线里拼（架构重构 J2）。
      final File l = File(
        '../packages/fushi_dictionary/lib/src/lookup/local_lookup.dart',
      );
      expect(l.existsSync(), isTrue, reason: '守卫目标文件必须存在：${l.path}');
      pipeline = l.readAsStringSync();
    });

    /// app 进管线的入口有两条（源码出现顺序）：
    ///  1. `DictionaryLookupService.lookup`（app 内完整查词）→ 预算变量 `effectiveMaxTerms`；
    ///  2. `_searchDictionaryPopup`（BUG-1525 加的扩展/远端 popupOnly 窄快路径）
    ///     → 预算变量 `maximumTerms`。
    ///
    /// 变量名不同是因为两条路径的预算来源不同（前者还要过 `overrideMaximumTerms`
    /// 覆盖），但**单位相同**：都是词头数（`buildLookupDocument` 里按
    /// `lookupHeadwordKey` 计数的那个预算），也都是本次真正会被消费掉的那个数。
    const List<String> engineBudgets = <String>[
      'effectiveMaxTerms',
      'maximumTerms',
    ];

    test('每个引擎调用点的 maxResults 都是该路径本次消费的词头预算', () {
      // 按语法树取：管线把调用方给的预算原样交给引擎……
      final List<Expression> engineCalls = callsNamed(
        DartSource(pipeline).unit,
        'FushiLookupRequest',
      ).toList(growable: false);
      expect(
        <String>[
          for (final Expression call in engineCalls)
            '${namedArgumentOf(call, 'text')?.toSource()}'
                '/${namedArgumentOf(call, 'maxResults')?.toSource()}',
        ],
        <String>['text.term/maxTerms'],
        reason: '管线里只有一处拼引擎请求，上限就是调用方的 maxTerms',
      );
      // ……调用方（每个 `runLocalLookup(…)`）给的 `maxTerms:` 就是本次消费的词头预算。
      final List<String> budgets = <String>[
        for (final Expression call in callsNamed(
          DartSource(source).unit,
          'runLocalLookup',
        ))
          namedArgumentOf(call, 'maxTerms')?.toSource() ?? '（没传）',
      ];
      // 逐点列名（而不是「至少一个」）：新增第三条查词路径必须来这里登记，顺带把
      // 「传硬编码 200」挡在门外——数字字面量虽然也能被 `[A-Za-z0-9_]+` 捕获，
      // 但绝不会等于登记表里的任何一个变量名。
      expect(
        budgets,
        engineBudgets,
        reason: 'BUG-1307：上限必须等于本次消费的词头预算，不得是硬编码常量',
      );
    });

    test('后台 FFI 缓存键上限与交给引擎的上限同源（都是 request.maxResults）', () {
      // 键里的上限一旦与引擎上限脱钩，load-more 就会命中首查的短结果集
      // （上一组用例守的正是这个后果）。
      expect(
        RegExp(
          r'buildFfiLookupCacheKey\(\s*term:\s*request\.text,\s*maxResults:\s*request\.maxResults,',
        ).hasMatch(worker),
        isTrue,
        reason: '缓存键必须用请求的上限',
      );
      expect(
        RegExp(
          r'_lookupWith\(\s*bindings,\s*handle,\s*request\.text,\s*maxResults:\s*request\.maxResults,',
        ).hasMatch(worker),
        isTrue,
        reason: '交给引擎的上限必须是同一个请求上限',
      );
    });

    test('不再存在 maximumDictionarySearchResults 这个独立上限常量', () {
      expect(
        source.contains('maximumDictionarySearchResults'),
        isFalse,
        reason: '独立的 200 常量已被删除；恢复它就是恢复 20 倍白解压',
      );
    });

    test('FFI 缓存读写都走带上限的 cacheKey', () {
      expect(
        worker.contains('cache?.get(cacheKey)'),
        isTrue,
        reason: '读 FFI 缓存必须用带上限的键，否则 load-more 被短结果集击穿',
      );
      expect(
        worker.contains('cache?.put(cacheKey, ffiResults,'),
        isTrue,
        reason: '写 FFI 缓存必须用带上限的键',
      );
      expect(
        source.contains('FushiDicts.instance.lookup('),
        isFalse,
        reason: '查词热路径不得再在 UI isolate 上同步调引擎',
      );
    });
  });
}
