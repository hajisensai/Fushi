import 'dart:async';

import 'package:test/test.dart';
import 'package:fushi/src/sync/texthooker_word_cache.dart';

/// 假分词器：每次请求留一个由测试手动放行的 completer（分词是引擎 isolate 里的命令）。
class _Tokenizer {
  final List<String> requested = <String>[];
  final List<Completer<List<String>>> pending = <Completer<List<String>>>[];

  Future<List<String>> call(String text) {
    requested.add(text);
    final Completer<List<String>> c = Completer<List<String>>();
    pending.add(c);
    return c.future;
  }

  /// 放行第 [index] 个请求：按字切。
  Future<void> finish(int index) async {
    pending[index].complete(requested[index].split(''));
    await pumpEventQueue();
  }
}

void main() {
  test('先给未分词的一整段，分词到了只补一次，之后不再闪', () async {
    final _Tokenizer tokenizer = _Tokenizer();
    int filled = 0;
    final TexthookerWordCache cache = TexthookerWordCache(
      tokenize: tokenizer.call,
      onTokenized: () => filled++,
    );
    // 第一帧：整行作为一段（各段拼回即原文）。
    expect(cache.wordsFor('l1', 'エル・プ'), <String>['エル・プ']);
    // 结果没回来前反复 rebuild：不重复发起分词。
    expect(cache.wordsFor('l1', 'エル・プ'), <String>['エル・プ']);
    expect(tokenizer.requested, <String>['エル・プ']);
    expect(filled, 0);

    await tokenizer.finish(0);
    expect(filled, 1, reason: '只通知页面重建一次');
    final List<String> words = cache.wordsFor('l1', 'エル・プ');
    expect(words, <String>['エ', 'ル', '・', 'プ']);
    // 之后每次 rebuild 都是同一份分好的词：不再发起、不再通知。
    expect(cache.wordsFor('l1', 'エル・プ'), same(words));
    await pumpEventQueue();
    expect(tokenizer.requested, hasLength(1));
    expect(filled, 1);
  });

  test('same id with grown text (progressive fold) re-tokenizes', () async {
    final _Tokenizer tokenizer = _Tokenizer();
    int filled = 0;
    final TexthookerWordCache cache = TexthookerWordCache(
      tokenize: tokenizer.call,
      onTokenized: () => filled++,
    );
    cache.wordsFor('l1', 'エル・プ');
    await tokenizer.finish(0);
    expect(cache.wordsFor('l1', 'エル・プ'), <String>['エ', 'ル', '・', 'プ']);
    // 折叠把同 id 的文本换成整句：必须重新分词，不能沿用前缀的结果。
    expect(cache.wordsFor('l1', 'エル・プサイ'), <String>['エル・プサイ']);
    expect(tokenizer.requested, <String>['エル・プ', 'エル・プサイ']);
    await tokenizer.finish(1);
    final List<String> grown = cache.wordsFor('l1', 'エル・プサイ');
    expect(grown, <String>['エ', 'ル', '・', 'プ', 'サ', 'イ']);
    expect(filled, 2);
    // 同 id 同文本仍只分一次。
    expect(cache.wordsFor('l1', 'エル・プサイ'), same(grown));
    expect(tokenizer.requested, hasLength(2));
  });

  test('迟到的旧文本结果不覆盖已换成新文本的那一行，也不通知', () async {
    final _Tokenizer tokenizer = _Tokenizer();
    int filled = 0;
    final TexthookerWordCache cache = TexthookerWordCache(
      tokenize: tokenizer.call,
      onTokenized: () => filled++,
    );
    cache.wordsFor('l1', 'エル');
    cache.wordsFor('l1', 'エル・プサイ');
    await tokenizer.finish(0);
    expect(filled, 0, reason: '那一行已经换了文本：旧结果作废');
    expect(cache.wordsFor('l1', 'エル・プサイ'), <String>['エル・プサイ']);
    await tokenizer.finish(1);
    expect(filled, 1);
    expect(cache.wordsFor('l1', 'エル・プサイ'), hasLength(6));
  });

  test('分词服务里已有这句的结果：直接用，连未分词那一帧都不出现', () async {
    final _Tokenizer tokenizer = _Tokenizer();
    int filled = 0;
    final TexthookerWordCache cache = TexthookerWordCache(
      tokenize: tokenizer.call,
      onTokenized: () => filled++,
      peek: (String text) => text == '猫だ' ? <String>['猫', 'だ'] : null,
    );
    expect(cache.wordsFor('l1', '猫だ'), <String>['猫', 'だ']);
    await pumpEventQueue();
    expect(tokenizer.requested, isEmpty);
    expect(filled, 0);
  });

  test('分词失败：这一行保持未分词，不通知、不抛到 zone', () async {
    int filled = 0;
    final TexthookerWordCache cache = TexthookerWordCache(
      tokenize: (String _) async => throw StateError('engine unavailable'),
      onTokenized: () => filled++,
    );
    expect(cache.wordsFor('l1', '猫だ'), <String>['猫だ']);
    await pumpEventQueue();
    expect(cache.wordsFor('l1', '猫だ'), <String>['猫だ']);
    expect(filled, 0);
  });

  test('evicts the oldest entry beyond maxEntries', () {
    final TexthookerWordCache cache = TexthookerWordCache(
      tokenize: (String text) async => <String>[text],
      onTokenized: () {},
      maxEntries: 2,
    );
    cache.wordsFor('a', 'A');
    cache.wordsFor('b', 'B');
    cache.wordsFor('c', 'C');
    expect(cache.length, 2);
  });
}
