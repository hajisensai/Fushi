import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

/// 基准：长文分词（整页 `wordsWithReadings` 这类一条大命令）在引擎 isolate 上跑时，紧接着发出的
/// 查词要等多久才拿到首个结果。词典引擎 isolate 是一条命令队列，查词与分词共用它；这里量的就是
/// 「查词排在一条大分词命令后面」的等待。
///
/// 可重复：同一份合成词典、同一段文本、同样的发起顺序，打印各轮的毫秒数（`[bench]` 行）。
/// 数字本身写进 PR 正文，不设毫秒阈值（机器忙时会抖，带阈值的用例会假红）；行为上钉住
/// 查词优先道（`_EngineOwner._pump` / `_sliced`）：分词进行中发出的查词**先于**那次分词
/// 完成回来。
///
/// 实测（2026-11-30，dist worker，4.8 万字 / 200 段整页）：没有优先道时整页分词约 145 ms，
/// 期间首个查词结果要等 138～144 ms（排在整条分词命令后面）。
///
/// fushidicts_ffi 动态库是硬依赖（native/crates.json：host_test_lib），缺库直接失败、不 skip。
void main() {
  late Directory root;
  late String dictDir;
  late List<String> page;

  setUpAll(() async {
    await FushiDicts.preloadTransformsFrom(
      (String key) => File('../../fushi/$key').readAsString(),
    );
    root = Directory.systemTemp.createTempSync('fushi_lookup_latency');
    // 4000 个词条：比单测里常用的几百条大一个量级，切分时每个位置都要真的查前缀。
    final List<String> words = <String>[
      for (int i = 0; i < 4000; i++)
        '${String.fromCharCode(0x4e00 + i % 2000)}'
            '${String.fromCharCode(0x3042 + i % 80)}'
            '${String.fromCharCode(0x3042 + (i * 7) % 80)}',
    ];
    final Archive archive = Archive();
    void add(String name, String content) {
      final List<int> bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    }

    add('index.json', '{"title":"LookupLatency","format":3,"revision":"1"}');
    add(
      'term_bank_1.json',
      jsonEncode(<Object>[
        for (final String w in words)
          <Object>[
            w,
            'よみ',
            '',
            '',
            0,
            <String>['g'],
            0,
            '',
          ],
      ]),
    );
    final File zip = File('${root.path}/d.zip')
      ..writeAsBytesSync(ZipEncoder().encode(archive)!);
    final FushiImportResult imported = await FushiDicts.importDictionary(
      zip.path,
      '${root.path}/out',
    );
    expect(imported.success, isTrue, reason: imported.error);
    dictDir = '${root.path}/out/${imported.title}';
    // 一整页：200 段、每段约 200 字（共约 4 万字），与浏览器扩展整页分词同量级。
    page = <String>[
      for (int p = 0; p < 200; p++)
        <String>[
          for (int i = 0; i < 60; i++)
            '${words[(p * 131 + i * 37) % words.length]}は',
        ].join(),
    ];
    await FushiDicts.disposeInstance();
    unawaited(
      FushiDicts.schedule(EngineLoadSpec(termPaths: <String>[dictDir])),
    );
    await FushiDicts.loadPendingAsync();
  });

  tearDownAll(() async {
    await FushiDicts.shutdown();
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // 临时目录清理失败不影响结论。
    }
  });

  FushiLookupRequest request() => FushiLookupRequest(
    text: page.first.substring(0, 8),
    maxResults: 10,
    scanLength: FushiDicts.defaultScanLength,
  );

  test('查词首个结果在长文分词并发时的等待（基准，打印毫秒）', () async {
    // 预热：首条命令要装集合、建缓存。
    await FushiDicts.lookup(request());
    await FushiDicts.tokenize(page.take(4).toList());

    final List<int> alone = <int>[];
    for (int i = 0; i < 5; i++) {
      final Stopwatch w = Stopwatch()..start();
      final FushiLookupOutcome? r = await FushiDicts.lookup(request());
      alone.add(w.elapsedMilliseconds);
      expect(r?.result?.entries, isNotEmpty);
    }

    final List<int> tokenizeOnly = <int>[];
    final List<int> underTokenize = <int>[];
    for (int i = 0; i < 3; i++) {
      final Stopwatch t = Stopwatch()..start();
      await FushiDicts.tokenize(page);
      tokenizeOnly.add(t.elapsedMilliseconds);

      // 先发整页分词，再立刻发一次查词（用户在分词进行中点了一个词）。
      final Stopwatch w = Stopwatch()..start();
      final Future<List<FushiTokenizedText>?> tokenizing = FushiDicts.tokenize(
        page,
      );
      bool tokenizeDone = false;
      unawaited(tokenizing.then((_) => tokenizeDone = true));
      final FushiLookupOutcome? r = await FushiDicts.lookup(request());
      underTokenize.add(w.elapsedMilliseconds);
      expect(r?.result?.entries, isNotEmpty);
      expect(
        tokenizeDone,
        isFalse,
        reason: 'the lookup must not wait behind the whole page tokenize',
      );
      expect((await tokenizing)!, hasLength(page.length));
    }
    final int chars = page.fold<int>(0, (int n, String s) => n + s.length);
    // ignore: avoid_print
    print(
      '[bench] page=${page.length} segments / $chars chars; '
      'lookup alone ms=$alone; tokenize(page, withReadings) ms=$tokenizeOnly; '
      'first lookup result while tokenizing ms=$underTokenize',
    );
  });
}
