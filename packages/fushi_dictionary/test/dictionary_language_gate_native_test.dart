import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/engine_testing.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

/// 词典语言把关（反馈 WIZUEQx1fY）在真原生库上的端到端：`initializeTyped` 的
/// `termLanguages` 经 FFI 把语言带进引擎，标成英语的词典不再被阿尔巴尼亚语的
/// -ur 规则查到 Our → O；未标注时行为不变；排序里 our 在 O 前面。引擎语义由 ctest
/// `dictionary_language_gate_lookup_test` 钉，这一组补上 Dart 封送这段。
///
/// fushidicts_ffi 动态库是硬依赖（native/crates.json：host_test_lib），缺库这一组直接失败、不 skip：
/// 加载器按 `FUSHI_DICTS_LIB` → 本仓 `native/fushidicts/prebuilt/<平台>/` 的顺序找
/// （`tool/native_libs.ps1` / `tool/bootstrap.sh` / dist worker / CI 的 host-test-libs 备）。
void main() {
  group('词典语言把关（真原生库）', () {
    late Directory root;
    late String dictPath;

    List<Object> row(String expression) => <Object>[
      expression,
      '',
      '',
      '',
      0,
      <String>['gloss of $expression'],
      0,
      '',
    ];

    bool deinflectsTo(List<FushiLookupResult> results, String expression) =>
        results.any(
          (FushiLookupResult r) =>
              r.term.expression == expression &&
              r.matched == 'Our' &&
              r.trace.isNotEmpty,
        );

    setUpAll(() async {
      await FushiDicts.preloadTransformsFrom(
        (String key) => File('../../fushi/$key').readAsString(),
      );
      root = Directory.systemTemp.createTempSync('fushi_dict_language_gate');
      final Archive archive = Archive();
      void add(String name, String content) {
        final List<int> bytes = utf8.encode(content);
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
      }

      // 整本无词性的 Yomitan 词典：空 rules 当通配，与 MDX / StarDict 同一形态。
      add('index.json', '{"title":"LangGateDart","format":3,"revision":"1"}');
      add(
        'term_bank_1.json',
        jsonEncode(<List<Object>>[
          row('our'),
          row('O'),
          for (final String s in [
            'poder',
            'puedo',
            'dormir',
            'hablar',
            'hacer',
            'pedir',
            'volver',
            'traducir',
            'seguir',
            'resolver',
            'querer',
          ])
            row(s),
        ]),
      );
      final File zip = File('${root.path}/gate.zip')
        ..writeAsBytesSync(ZipEncoder().encode(archive)!);
      final FushiImportResult imported = await FushiDicts.importDictionary(
        zip.path,
        '${root.path}/out',
      );
      expect(imported.success, isTrue, reason: imported.error);
      dictPath = '${root.path}/out/${imported.title}';
    });

    tearDownAll(() async {
      EngineUnderTest.dispose();
      root.deleteSync(recursive: true);
    });

    test('西语词干变化限定完整词形，原词优先且不越过语言闸门', () {
      List<String> words(String input) => EngineUnderTest.instance
          .lookup(input, maxResults: 32)
          .where((FushiLookupResult r) => r.matched == input)
          .map((FushiLookupResult r) => r.term.expression)
          .toList();
      EngineUnderTest.load(
        termPaths: <String>[dictPath],
        termLanguages: <String, String>{dictPath: 'es-MX'},
      );
      expect(words('puedo').first, 'puedo');
      for (final MapEntry<String, String> pair in const <String, String>{
        'puedo': 'poder',
        'quieres': 'querer',
        'durmiendo': 'dormir',
        'pidieron': 'pedir',
        'hablamos': 'hablar',
        'hagan': 'hacer',
        'vuelven': 'volver',
        'tradujeron': 'traducir',
        'sigo': 'seguir',
        'resueltas': 'resolver',
      }.entries) {
        expect(words(pair.key), contains(pair.value), reason: pair.key);
      }
      expect(words('superpuedo'), isNot(contains('poder')));
      expect(words('puedemos'), isNot(contains('poder')));
      EngineUnderTest.load(
        termPaths: <String>[dictPath],
        termLanguages: <String, String>{dictPath: 'en'},
      );
      expect(words('puedo'), isNot(contains('poder')));
    });
    test('未标注语言：别的语言的还原链照旧接受，但 our 排在 O 前面', () {
      EngineUnderTest.load(termPaths: <String>[dictPath]);
      final List<FushiLookupResult> results = EngineUnderTest.instance.lookup(
        'Our',
        maxResults: 16,
      );
      expect(results.first.term.expression, 'our');
      expect(deinflectsTo(results, 'O'), isTrue);
    });

    test('标成英语：Our 不再被阿尔巴尼亚语规则还原成 O，精确命中不受影响', () {
      EngineUnderTest.load(
        termPaths: <String>[dictPath],
        termLanguages: <String, String>{dictPath: 'en-US'},
      );
      final List<FushiLookupResult> results = EngineUnderTest.instance.lookup(
        'Our',
        maxResults: 16,
      );
      expect(results.first.term.expression, 'our');
      expect(deinflectsTo(results, 'O'), isFalse);
      expect(
        EngineUnderTest.instance
            .lookup('O', maxResults: 16)
            .map((FushiLookupResult r) => r.term.expression),
        contains('O'),
      );
    });

    test('引擎 isolate 的装载（schedule → 查词）同样带上语言', () async {
      addTearDown(FushiDicts.shutdown);
      Future<List<String>> headwords() async {
        final FushiLookupOutcome? outcome = await FushiDicts.lookup(
          const FushiLookupRequest(
            text: 'Our',
            maxResults: 16,
            scanLength: FushiDicts.defaultScanLength,
          ),
        );
        return <String>[
          for (final LookupHeadword h
              in outcome?.result?.document.headwords ??
                  const <LookupHeadword>[])
            h.expression,
        ];
      }

      unawaited(
        FushiDicts.schedule(EngineLoadSpec(termPaths: <String>[dictPath])),
      );
      expect(await headwords(), contains('O'), reason: '未标注：照旧接受');
      unawaited(
        FushiDicts.schedule(
          EngineLoadSpec(
            termPaths: <String>[dictPath],
            termLanguages: <String, String>{dictPath: 'en'},
          ),
        ),
      );
      final List<String> tagged = await headwords();
      expect(tagged, isNot(contains('O')), reason: '语言变了要重装，且立刻生效');
      expect(tagged, isNotEmpty);
    });
  });
}
