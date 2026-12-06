import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/texthooker_word_cache.dart';

/// 假分词命令：每次请求留一个由测试手动放行的 completer（分词是引擎 isolate 里的命令）。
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

  /// 第 [index] 个请求以 [error] 失败。
  Future<void> fail(int index, Object error) async {
    pending[index].completeError(error);
    await pumpEventQueue();
  }
}

/// 收集 [FlutterError.reportError] 交出来的错误（测试期间替换 onError）。
List<FlutterErrorDetails> _captureReports() {
  final List<FlutterErrorDetails> reports = <FlutterErrorDetails>[];
  final FlutterExceptionHandler? previous = FlutterError.onError;
  FlutterError.onError = reports.add;
  addTearDown(() => FlutterError.onError = previous);
  return reports;
}

void main() {
  test('先给未分词的一整段，分词到了只补一次，之后不再闪', () async {
    final _Tokenizer tokenizer = _Tokenizer();
    int filled = 0;
    final TexthookerWordCache cache = TexthookerWordCache.withTokenizer(
      words: tokenizer.call,
      onChanged: () => filled++,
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
    expect(cache.failure, isNull);
  });

  test('same id with grown text (progressive fold) re-tokenizes', () async {
    final _Tokenizer tokenizer = _Tokenizer();
    int filled = 0;
    final TexthookerWordCache cache = TexthookerWordCache.withTokenizer(
      words: tokenizer.call,
      onChanged: () => filled++,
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
    final TexthookerWordCache cache = TexthookerWordCache.withTokenizer(
      words: tokenizer.call,
      onChanged: () => filled++,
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
    final TexthookerWordCache cache = TexthookerWordCache.withTokenizer(
      words: tokenizer.call,
      onChanged: () => filled++,
      peek: (String text) => text == '猫だ' ? <String>['猫', 'だ'] : null,
    );
    expect(cache.wordsFor('l1', '猫だ'), <String>['猫', 'だ']);
    await pumpEventQueue();
    expect(tokenizer.requested, isEmpty);
    expect(filled, 0);
  });

  test('分词失败不吞：记下错误、通知页面、交给 FlutterError；暂停发命令直到重试', () async {
    final List<FlutterErrorDetails> reports = _captureReports();
    final _Tokenizer tokenizer = _Tokenizer();
    int filled = 0;
    final TexthookerWordCache cache = TexthookerWordCache.withTokenizer(
      words: tokenizer.call,
      onChanged: () => filled++,
    );
    final StateError boom = StateError('engine unavailable');
    expect(cache.wordsFor('l1', '猫だ'), <String>['猫だ']);
    await tokenizer.fail(0, boom);

    expect(cache.failure, same(boom));
    expect(filled, 1, reason: '页面要重建出错误条');
    expect(reports.single.exception, same(boom));
    expect(reports.single.stack, isNotNull);
    expect(cache.wordsFor('l1', '猫だ'), <String>['猫だ']);

    // 失败期间新来的行先显示未分词，不再发命令。
    expect(cache.wordsFor('l2', '犬だ'), <String>['犬だ']);
    await pumpEventQueue();
    expect(tokenizer.requested, <String>['猫だ']);

    // 重试：失败的行和攒下的行各发一次。
    cache.retry();
    expect(cache.failure, isNull);
    expect(filled, 2);
    expect(tokenizer.requested, <String>['猫だ', '猫だ', '犬だ']);
    await tokenizer.finish(1);
    await tokenizer.finish(2);
    expect(cache.wordsFor('l1', '猫だ'), <String>['猫', 'だ']);
    expect(cache.wordsFor('l2', '犬だ'), <String>['犬', 'だ']);
    expect(cache.failure, isNull);
    expect(reports, hasLength(1));
  });

  test('retry without a failure does nothing', () async {
    final _Tokenizer tokenizer = _Tokenizer();
    int filled = 0;
    final TexthookerWordCache cache = TexthookerWordCache.withTokenizer(
      words: tokenizer.call,
      onChanged: () => filled++,
    );
    cache.wordsFor('l1', '猫だ');
    cache.retry();
    expect(tokenizer.requested, <String>['猫だ']);
    expect(filled, 0);
  });

  test('evicts the oldest entry beyond maxEntries', () {
    final TexthookerWordCache cache = TexthookerWordCache.withTokenizer(
      words: (String text) async => <String>[text],
      onChanged: () {},
      maxEntries: 2,
    );
    cache.wordsFor('a', 'A');
    cache.wordsFor('b', 'B');
    cache.wordsFor('c', 'C');
    expect(cache.length, 2);
  });
}
