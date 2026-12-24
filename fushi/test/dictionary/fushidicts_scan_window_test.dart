import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

/// `FushiDicts.matchedLength` 只把查询串的扫描窗口交给原生：引擎结果只依赖前
/// scanLength 个码点（候选前缀 + BUG-3212 关西方言保护结构），外加窗口后的第一个码点
/// （`scan_candidates` 判断是否切在拉丁单词中间）。窗口少截一个码点就会改变匹配长度，
/// 所以这里钉住「前 scanLength + 1 个码点」。
///
/// 取代原 `japanese_match_length_cache_key_test.dart`：那份测的是已删除的 Dart 侧
/// 匹配长度缓存键（`JapaneseLanguage.matchLengthCacheKey`，只取 16 个码点、漏掉了
/// 第 17 个码点的拉丁边界判定）；缓存现在在原生句柄里，键就是原生自己截的窗口
/// （native/fushidicts/tests/tokenize_batch_test.cpp 守）。
///
/// 扫描窗口可设置（反馈 ezCjUoU2QM）：窗口、夹取、两层缓存键都随设置走，接线守卫钉住
/// 「查词请求与结果缓存键用同一个值」。真原生库上的端到端（长词头只在窗口够长时命中，
/// 查词 / 匹配长度 / 分词同口径）在 packages/fushi_dictionary/test/background_tokenize_native_test.dart。
void main() {
  // 窗口截取机制与出厂值无关：钉一个 16 码点的窗口来测（出厂值 32 在下方单独断言）。
  const int scan = 16;
  const int window = scan + 1;

  test('窗口是前 scanLength + 1 个码点', () {
    const String text = 'もらうためには何をすればいいのかしらと思った';
    final String w = FushiDicts.scanWindowOf(text, scanLength: scan);
    expect(w.runes.length, window);
    expect(text.startsWith(w), isTrue);
  });

  test('短于窗口的查询串原样返回', () {
    expect(FushiDicts.scanWindowOf('もらうた'), 'もらうた');
    expect(FushiDicts.scanWindowOf(''), '');
  });

  test('增补平面字按一个码点计，不在代理对中间截断', () {
    final String text = '𠮷' * 40;
    final String w = FushiDicts.scanWindowOf(text, scanLength: scan);
    expect(w.runes.length, window);
    expect(w, '𠮷' * window);
  });

  test('第 17 个码点进窗口（拉丁单词边界判定要看它）', () {
    const String head = 'もらうためには何をすればいいの';
    expect(head.runes.length, 15);
    expect(
      FushiDicts.scanWindowOf('$headかbz', scanLength: scan),
      isNot(FushiDicts.scanWindowOf('$headかcz', scanLength: scan)),
    );
    // 第 18 个码点起引擎看不到。
    expect(
      FushiDicts.scanWindowOf('$headかaxyz', scanLength: scan),
      FushiDicts.scanWindowOf('$headかa123', scanLength: scan),
    );
  });

  group('扫描窗口可设置（反馈 ezCjUoU2QM）', () {
    late int Function() saved;
    setUp(() => saved = FushiDicts.scanLengthReader);
    tearDown(() => FushiDicts.scanLengthReader = saved);

    test('窗口随 scanLength 走：前 scanLength + 1 个码点', () {
      final String text = 'あ' * 40;
      expect(FushiDicts.scanWindowOf(text, scanLength: 24).runes.length, 25);
      expect(FushiDicts.scanWindowOf(text, scanLength: 8).runes.length, 9);
    });

    test('没装配的宿主读出厂值；装配后读偏好并夹到合法区间', () {
      expect(FushiDicts.defaultScanLength, 16);
      // 不带后缀的旧键 / 旧语料指纹钉在 16，不随出厂值走。
      expect(FushiDicts.unsuffixedCacheScanLength, 16);
      expect(
        FushiDicts.defaultScanLength,
        inInclusiveRange(FushiDicts.minScanLength, FushiDicts.maxScanLength),
      );
      FushiDicts.scanLengthReader = () => 24;
      expect(FushiDicts.scanLength, 24);
      FushiDicts.scanLengthReader = () => 1000;
      expect(FushiDicts.scanLength, FushiDicts.maxScanLength);
      FushiDicts.scanLengthReader = () => -3;
      expect(FushiDicts.scanLength, FushiDicts.minScanLength);
    });

    test('出厂值按查词语言分：英语与印地语 32，其余与未知 16', () {
      expect(FushiDicts.englishDefaultScanLength, 32);
      expect(FushiDicts.hindiDefaultScanLength, 32);
      for (final String tag in <String>[
        'en',
        'en-GB',
        'EN_us',
        ' en ',
        'hi',
        'hi-IN',
        'HI_in',
        ' hi ',
      ]) {
        expect(FushiDicts.defaultScanLengthFor(tag), 32, reason: tag);
      }
      for (final String? tag in <String?>[
        null,
        '',
        'ja',
        'zh-Hans',
        'eng',
        'hin',
      ]) {
        expect(FushiDicts.defaultScanLengthFor(tag), 16, reason: '$tag');
      }
    });

    test('偏好把查词窗口按语言、把语料窗口按与语言无关的值绑到引擎', () {
      final String prefs = File(
        'lib/src/models/preferences_repository.dart',
      ).readAsStringSync();
      // 查词语言只在 [PreferencesRepository.lookupLanguage] 一处取（装配的
      // lookupLanguageReader，没装配落全局默认内容语言），扫描窗口与 TTS 兜底共用。
      expect(
        prefs,
        contains(
          'FushiDicts.scanLengthReader = () => lookupScanLengthFor(lookupLanguage);',
        ),
      );
      expect(
        RegExp(
          r'String\? get lookupLanguage =>\s*'
          r'lookupLanguageReader\?\.call\(\) \?\? defaultContentLanguage;',
        ).hasMatch(prefs),
        isTrue,
      );
      // 语料跨全库多种语言：随当前查词语言走会让语料指纹来回变、整库重建。
      expect(
        prefs,
        contains(
          'FushiDicts.corpusScanLengthReader = () => lookupScanLengthFor(null);',
        ),
      );
      final String corpus = File(
        'lib/src/corpus/library_corpus_service.dart',
      ).readAsStringSync();
      expect(corpus, contains('scanLength: FushiDicts.corpusScanLength,'));
      expect(corpus, isNot(contains('FushiDicts.scanLength')));
      final String engine = File(
        '../packages/fushi_dictionary/lib/src/engine/fushidicts.dart',
      ).readAsStringSync();
      expect(
        RegExp(
          r'runWithCorpusTerms<T>\([^{]*\{\s*final int window = corpusScanLength;',
        ).hasMatch(engine),
        isTrue,
      );
    });

    test('原始结果缓存键：出厂值逐字不变，其余带 /s<n>', () {
      expect(
        buildFfiLookupCacheKey(term: '図書館', maxResults: 10, scanLength: 16),
        '3:図書館/10',
      );
      expect(
        buildFfiLookupCacheKey(
          term: '図書館',
          maxResults: 10,
          scanLength: 24,
          chineseSimpToTrad: true,
        ),
        '3:図書館/10/s24/zh',
      );
    });

    test('窗口长度相同而设置不同也不撞键（S+1 个码点的串在 S 与 S+1 下窗口一样）', () {
      final String text = 'あ' * 17;
      expect(
        FushiDicts.scanWindowOf(text, scanLength: 16),
        FushiDicts.scanWindowOf(text, scanLength: 17),
      );
      expect(
        buildFfiLookupCacheKey(term: text, maxResults: 10, scanLength: 16),
        isNot(
          buildFfiLookupCacheKey(term: text, maxResults: 10, scanLength: 17),
        ),
      );
    });

    test('窗口外的余文按当前设置截：24 码点窗口内的差异进键', () {
      final String head = 'あ' * 20;
      expect(
        buildFfiLookupCacheKey(term: '$headいう', maxResults: 5, scanLength: 24),
        isNot(
          buildFfiLookupCacheKey(
            term: '$headいえ',
            maxResults: 5,
            scanLength: 24,
          ),
        ),
      );
      // 32 码点窗口（英语出厂值）下第 21、22 个码点仍在窗口内，差异进键。
      expect(
        buildFfiLookupCacheKey(term: '$headいう', maxResults: 5, scanLength: 32),
        isNot(
          buildFfiLookupCacheKey(
            term: '$headいえ',
            maxResults: 5,
            scanLength: 32,
          ),
        ),
      );
      expect(
        buildFfiLookupCacheKey(term: '$headいう', maxResults: 5, scanLength: 16),
        buildFfiLookupCacheKey(term: '$headいえ', maxResults: 5, scanLength: 16),
        reason: '16 码点窗口只到第 17 个码点',
      );
    });
  });

  group('接线守卫：查词请求与结果缓存键用同一个扫描窗口', () {
    test('app 两条引擎入口都把同一个 scanLength 交给查词管线与缓存键', () {
      // 本机查词在 DictionaryLookupService，替对端 / 扩展查词在互联域装配的远端查词服务。
      final String source =
          File(
            'lib/src/sync/sync_host_assembly/host_remote_lookup_service.part.dart',
          ).readAsStringSync() +
          File(
            'lib/src/models/dictionary_lookup_service.dart',
          ).readAsStringSync();
      // 引擎请求只在管线（local_lookup.dart 的 runLocalLookup）里拼；app 这边是两处
      // 调用（本机查词、替对端 / 扩展查词）。
      expect(
        RegExp(r'FushiLookupRequest\(').hasMatch(source),
        isFalse,
        reason: 'app 不自己拼引擎请求（local_lookup_single_entry_guard_test）',
      );
      final int calls = RegExp(r'runLocalLookup\(').allMatches(source).length;
      expect(calls, 2, reason: '入口数变了就重新核对这条守卫');
      expect(
        RegExp(
          r'runLocalLookup\([^;]*?\bscanLength:\s*scanLength,',
        ).allMatches(source).length,
        calls,
      );
      expect(
        RegExp(
          r'buildSearchCacheKey\([^)]*scanLength:\s*scanLength,',
        ).allMatches(source).length,
        2,
      );
      // 两处都按本次查词语言取窗口（英语 32、其余 16），不读语言无关的全局值。
      expect(
        RegExp(
          r'final int scanLength = _host\.lookupScanLengthFor\(',
        ).allMatches(source).length,
        2,
      );
      expect(RegExp(r'=\s*FushiDicts\.scanLength\b').hasMatch(source), isFalse);
      // 管线把调用方给的那个值原样交给引擎请求（不给才现取）。
      final String pipeline = File(
        '../packages/fushi_dictionary/lib/src/lookup/local_lookup.dart',
      ).readAsStringSync();
      expect(
        pipeline,
        contains('scanLength: scanLength ?? FushiDicts.scanLength,'),
      );
    });

    test('后台 worker 的缓存键与引擎调用都用 request.scanLength', () {
      final String worker = File(
        '../packages/fushi_dictionary/lib/src/engine/background_lookup.dart',
      ).readAsStringSync();
      expect(
        RegExp(
          r'buildFfiLookupCacheKey\(\s*term:\s*request\.text,\s*maxResults:\s*request\.maxResults,\s*scanLength:\s*request\.scanLength,',
        ).hasMatch(worker),
        isTrue,
      );
      expect(
        RegExp(
          r'_lookupWith\(\s*bindings,\s*handle,\s*request\.text,\s*maxResults:\s*request\.maxResults,\s*scanLength:\s*request\.scanLength,',
        ).hasMatch(worker),
        isTrue,
      );
    });

    test('引擎包里不再有直接把出厂常量交给原生的调用', () {
      final String engine = File(
        '../packages/fushi_dictionary/lib/src/engine/fushidicts.dart',
      ).readAsStringSync();
      // 出厂常量只允许出现在声明、默认值与 reader 里；交给原生的一律是变量。
      expect(
        RegExp(r',\s*defaultScanLength,').hasMatch(engine),
        isFalse,
        reason: '原生调用的 scan_length 实参必须读设置，不能写死出厂值',
      );
    });
  });
}
