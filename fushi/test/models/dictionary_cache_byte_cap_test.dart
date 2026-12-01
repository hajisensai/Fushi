// 查词缓存字节封顶接线守卫。
//
// 背景：`DictionaryRepository` 的两个查词缓存原先只按条数（2000）封顶，
// 单条 DictionarySearchResult 含 popupJson 实测 54-231KB，长会话可涨到
// 几百 MB 常驻，且 lowMemoryMode 不缩它们。现在两缓存带估算字节上限
// （32MB / 低内存 8MB，条数兜底保留），本文件守住三件事：
// 1. 顶层估算函数的口径（popupJson×2 是大头、宁可高估、单调）；
// 2. 仓库两缓存真的按字节淘汰，且 lowMemory 信号运行期翻转即生效；
// 3. app_model.dart 的两个构造点都接了 isLowMemory（源码扫描——AppModel
//    初始化链路挂着真实 FFI/文件系统，widget 测试无法整链构造）。
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi/src/models/dictionary_repository.dart';

FushiDatabase _testDb() {
  return FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
}

/// 造一条估算体积由 [popupJsonChars] 主导的搜索结果（估算 ≈ 2×chars）。
DictionarySearchResult _bigSearchResult(String term, int popupJsonChars) {
  final DictionarySearchResult result = DictionarySearchResult(
    searchTerm: term,
    entries: [DictionaryEntry(word: term, meaning: 'meaning')],
    bestLength: term.length,
  );
  result.popupJson = 'j' * popupJsonChars;
  return result;
}

void main() {
  group('size estimators', () {
    test('estimateDictionarySearchResultBytes counts popupJson at 2 bytes '
        'per UTF-16 code unit', () {
      final DictionarySearchResult without = _bigSearchResult('猫', 0)
        ..popupJson = null;
      final DictionarySearchResult with100k = _bigSearchResult('猫', 100000);
      final int delta =
          estimateDictionarySearchResultBytes(with100k) -
          estimateDictionarySearchResultBytes(without);
      expect(delta, 200000, reason: 'popupJson 是缓存大头，必须按 UTF-16 每字符 2 字节精确计入');
      expect(
        estimateDictionarySearchResultBytes(with100k),
        greaterThanOrEqualTo(200000),
      );
    });

    test('estimateDictionarySearchResultBytes counts entries and kanji '
        'results and never returns a trivial size', () {
      final DictionarySearchResult result = DictionarySearchResult(
        searchTerm: '猫',
        entries: [
          DictionaryEntry(word: '猫', reading: 'ねこ', meaning: 'x' * 500),
        ],
        kanjiResults: const [
          FushiKanjiResult(
            character: '猫',
            onyomi: 'ビョウ',
            kunyomi: 'ねこ',
            radical: '犭',
            strokes: 11,
            meanings: ['cat'],
            dictName: 'kanjidic',
          ),
        ],
      );
      // meaning 500 字符 ×2 = 1000 字节起步，加对象开销必须只多不少。
      expect(
        estimateDictionarySearchResultBytes(result),
        greaterThanOrEqualTo(1000),
      );
    });
    // estimateFushiLookupResultsBytes 随原始结果缓存搬进了 fushi_dictionary，
    // 口径测试见 packages/fushi_dictionary/test/background_lookup_test.dart。
  });

  group('DictionaryRepository byte-capped caches', () {
    late FushiDatabase db;

    setUp(() {
      db = _testDb();
    });

    tearDown(() async {
      await db.close();
    });

    // 低内存上限 8MB；每条 popupJson 3M 字符 → 估算 ≈ 6MB：单条可驻留，
    // 两条 12MB 必超限 → 最旧的被淘汰。
    const int bigChars = 3 * 1000 * 1000;

    test('low-memory mode caps the search cache at 8MB (oldest evicted)', () {
      final DictionaryRepository repo = DictionaryRepository(
        db,
        isLowMemory: () => true,
      );
      repo.cacheSearchResult('a', _bigSearchResult('a', bigChars));
      expect(repo.getCachedSearch('a'), isNotNull);
      repo.cacheSearchResult('b', _bigSearchResult('b', bigChars));
      expect(
        repo.getCachedSearch('a'),
        isNull,
        reason: '低内存 8MB 上限下两条 6MB 结果放不下，最旧的必须被淘汰',
      );
      expect(repo.getCachedSearch('b'), isNotNull);
      repo.dispose();
    });

    test('normal mode keeps the same two results (32MB cap)', () {
      final DictionaryRepository repo = DictionaryRepository(
        db,
        isLowMemory: () => false,
      );
      repo.cacheSearchResult('a', _bigSearchResult('a', bigChars));
      repo.cacheSearchResult('b', _bigSearchResult('b', bigChars));
      expect(repo.getCachedSearch('a'), isNotNull);
      expect(repo.getCachedSearch('b'), isNotNull);
      repo.dispose();
    });

    // 原始引擎结果缓存住在后台查词 isolate 里（FushiLookupFfiCache，淘汰规则见
    // packages/fushi_dictionary/test/background_lookup_test.dart）；仓库只负责把
    // 「此刻该用的上限」随每次请求带过去，低内存开关翻转即生效。
    test('ffi lookup cache budget follows the low-memory signal', () {
      bool lowMemory = true;
      final DictionaryRepository repo = DictionaryRepository(
        db,
        isLowMemory: () => lowMemory,
      );
      expect(
        repo.ffiLookupCacheBudgetBytes,
        DictionaryRepository.ffiLookupCacheMaxBytesLowMemory,
      );
      lowMemory = false;
      expect(
        repo.ffiLookupCacheBudgetBytes,
        DictionaryRepository.ffiLookupCacheMaxBytes,
      );
      repo.dispose();
    });

    test('flipping low-memory at runtime shrinks on the next cache write', () {
      bool lowMemory = false;
      final DictionaryRepository repo = DictionaryRepository(
        db,
        isLowMemory: () => lowMemory,
      );
      repo.cacheSearchResult('a', _bigSearchResult('a', bigChars));
      repo.cacheSearchResult('b', _bigSearchResult('b', bigChars));
      // 32MB 下两条都在。注意 get 会刷新 recency，按 a→b 顺序各读一次，
      // 读完 LRU 顺序仍是 a（最旧）→ b。
      expect(repo.getCachedSearch('a'), isNotNull);
      expect(repo.getCachedSearch('b'), isNotNull);
      lowMemory = true;
      repo.cacheSearchResult('c', _bigSearchResult('c', 100));
      // 下一次写入即应用 8MB：a 被淘汰；b（6MB）+ c（小）still ≤ 8MB。
      expect(
        repo.getCachedSearch('a'),
        isNull,
        reason: '低内存开关翻转后，下一次缓存写入必须立即按 8MB 收缩',
      );
      expect(repo.getCachedSearch('b'), isNotNull);
      expect(repo.getCachedSearch('c'), isNotNull);
      repo.dispose();
    });

    test('clearDictionaryResultsCache still empties both caches '
        '(BUG-171/BUG-177 clear semantics unchanged)', () {
      final DictionaryRepository repo = DictionaryRepository(
        db,
        isLowMemory: () => false,
      );
      repo.cacheSearchResult('a', _bigSearchResult('a', 100));
      final int epoch = repo.resultsCacheEpoch;
      repo.clearDictionaryResultsCache();
      expect(repo.getCachedSearch('a'), isNull);
      expect(
        repo.resultsCacheEpoch,
        isNot(epoch),
        reason: '在飞的后台查词据代次判断能否写回缓存',
      );
      // clear 后记账归零：再次写入仍能正常驻留。
      repo.cacheSearchResult('b', _bigSearchResult('b', 100));
      expect(repo.getCachedSearch('b'), isNotNull);
      repo.dispose();
    });
  });

  group('app_model wiring guard (source scan)', () {
    // AppModel 的初始化链路挂着真实 FFI 引擎 + 文件系统，flutter_test 无法
    // 整链构造；最强可落地守卫是源码扫描：DictionaryRepository 只在开库会话时
    // （`_beginDatabaseSession`，主进程 initialise 与 :popup 进程
    // initialiseForDictionaryPopup 共用，BUG-5637）建一处，必须接 isLowMemory，
    // 否则低内存模式永远拿不到 8MB 上限。
    test('the DictionaryRepository construction site passes isLowMemory', () {
      final File f = File('lib/src/models/app_model.dart');
      expect(
        f.existsSync(),
        isTrue,
        reason: 'app_model.dart not found at ${f.absolute.path}',
      );
      final String src = f.readAsStringSync();

      // 构造点写在交给 `_ownDictionaryRepository` 的工厂里（测试 seam 注入替身时不建）。
      const String marker = 'DictionaryRepository(';
      int found = 0;
      int from = 0;
      while (true) {
        final int at = src.indexOf(marker, from);
        if (at < 0) break;
        // 跳过 import/注释里的出现：只统计 `DictionaryRepository(` 后真正的
        // 构造实参段（到配对右括号为止）。
        final String window = src.substring(
          at,
          _matchingParen(src, at + marker.length - 1) + 1,
        );
        // 生产的两个构造点都建在这一代的连接上（`session.database`）。
        if (window
            .substring(marker.length)
            .trimLeft()
            .startsWith('session.database')) {
          found++;
          expect(
            window.contains('isLowMemory'),
            isTrue,
            reason:
                '第 $found 个 DictionaryRepository 构造点未接 isLowMemory，'
                '低内存模式将无法收缩查词缓存（32MB→8MB）',
          );
        }
        from = at + marker.length;
      }
      expect(
        found,
        1,
        reason:
            'app_model.dart 应只有开库会话处一个构造点（两条初始化路径共用）；'
            '数量变化时请同步更新本守卫',
      );
    });
  });
}

/// [open] 处的 `(` 配对的 `)` 下标（没配上就到文末）。
int _matchingParen(String src, int open) {
  int depth = 0;
  for (int i = open; i < src.length; i++) {
    final String c = src[i];
    if (c == '(') depth++;
    if (c == ')' && --depth == 0) return i;
  }
  return src.length - 1;
}
