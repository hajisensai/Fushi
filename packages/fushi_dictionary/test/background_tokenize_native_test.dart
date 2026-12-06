import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/engine_testing.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';
import 'package:fushi_dictionary/src/language/implementations/japanese_language.dart';

/// 词典引擎 isolate（`FushiDicts` 的命令）在真原生库上的端到端：分词 / 查词 / 装载
/// 时机 / 释放映射 / 维护扫描。句柄只在引擎 isolate 里（架构重构 J3），宿主发命令。
///
/// 同步参照用 [EngineUnderTest]（测试进程里直接握着的一个引擎，装同一套词典）：
/// 引擎 isolate 回来的结果必须与它逐字段相同。
///
/// fushidicts_ffi 动态库是硬依赖（native/crates.json：host_test_lib），缺库这一组直接失败、不 skip：
/// 加载器按 `FUSHI_DICTS_LIB` → 本仓 `native/fushidicts/prebuilt/<平台>/` 的顺序找
/// （`tool/native_libs.ps1` / `tool/bootstrap.sh` / dist worker / CI 的 host-test-libs 备）。

/// 让引擎 isolate 从空开始装 [spec]（先销毁：与已装的那份相等的 spec 不会重装）。
Future<EngineSnapshot> loadEngine(EngineLoadSpec spec) async {
  await FushiDicts.disposeInstance();
  unawaited(FushiDicts.schedule(spec));
  return FushiDicts.loadPendingAsync();
}

/// 20 个码点的词头：比出厂扫描窗口（16）长、比上限（32）短。
const String kLongHeadword = 'あいうえおかきくけこさしすせそたちつてと';

void main() {
  group('后台分词（真原生库）', () {
    late Directory root;
    late String dictDir;
    late String text;
    late List<int> syncLengths;

    setUpAll(() async {
      await FushiDicts.preloadTransformsFrom(
        (String key) => File('../../fushi/$key').readAsString(),
      );
      root = Directory.systemTemp.createTempSync('fushi_bg_tokenize');
      final List<String> words = <String>[
        for (int i = 0; i < 200; i++)
          '漢${String.fromCharCode(0x3042 + i % 80)}'
              '${String.fromCharCode(0x3042 + (i * 7) % 80)}',
      ];
      final Archive archive = Archive();
      void add(String name, String content) {
        final List<int> bytes = utf8.encode(content);
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
      }

      add('index.json', '{"title":"BgTokenize","format":3,"revision":"1"}');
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
      final StringBuffer sb = StringBuffer();
      for (int i = 0; sb.length < 8000; i++) {
        sb
          ..write(words[(i * 37) % words.length])
          ..write('は');
      }
      text = sb.toString();
      // 同步参照只在这里算一次，随后放掉句柄：本组要覆盖写词典文件。
      syncLengths = EngineUnderTest.load(
        termPaths: <String>[dictDir],
      ).tokenize(text, withReadings: false).lengths;
      EngineUnderTest.dispose();
    });

    tearDownAll(() async {
      EngineUnderTest.dispose();
      await FushiDicts.shutdown();
      try {
        root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录清理失败不影响结论。
      }
    });

    EngineLoadSpec spec() => EngineLoadSpec(termPaths: <String>[dictDir]);

    Future<List<int>?> lengthsOf(String t) async => (await FushiDicts.tokenize(
      <String>[t],
      withReadings: false,
    ))?[0].lengths;

    test('引擎命令的切分与同步切分逐位相同，且在引擎 isolate 上算', () async {
      await loadEngine(spec());
      final List<FushiTokenizedText>? bg = await FushiDicts.tokenize(<String>[
        text,
        '',
        '漢',
      ], withReadings: true);
      expect(bg![0].lengths, syncLengths);
      expect(bg[0].readings, hasLength(syncLengths.length));
      expect(bg[0].readings.where((String r) => r == 'よみ'), isNotEmpty);
      expect(bg[1].lengths, isEmpty);
      expect(bg[2].lengths, <int>[1]);
      expect(debugLastEngineIsolate, kDictEngineIsolateName);

      final List<List<({String text, String reading})>> words =
          await JapaneseLanguage.instance.textsToWordsWithReadings(<String>[
            text.substring(0, 30),
          ]);
      expect(words.single.map((s) => s.text).join(), text.substring(0, 30));
    });

    test('排期后不等装载、立刻发命令：一定按新集合算（F4）', () async {
      await FushiDicts.disposeInstance();
      // 只排期，不 loadPendingAsync：下一条内容命令自己先把它装完。
      unawaited(FushiDicts.schedule(spec()));
      expect(await lengthsOf(text), syncLengths);
      expect(await FushiDicts.matchedLength(text), syncLengths.first);
      // 换成空集合后同样立刻生效：不会拿旧引擎先答一次。
      unawaited(FushiDicts.schedule(const EngineLoadSpec()));
      expect(await lengthsOf(text), isNot(syncLengths));
      expect(await FushiDicts.matchedLength(text), lessThan(syncLengths.first));
      expect(FushiDicts.snapshot.termDictionaryPaths, isEmpty);
    });

    test('分词按句缓存跟着引擎代次：排期新集合后旧切分作废，在飞的不进新一代缓存', () async {
      await loadEngine(spec());
      TokenizationService.resetForTest();
      addTearDown(TokenizationService.resetForTest);
      final String sentence = text.substring(0, 40);
      final List<String> first = await TokenizationService.words(sentence);
      expect(first.join(), sentence);
      expect(TokenizationService.peek(sentence), same(first));

      // 换集合（排期即换代，不等装完）：旧切分一条都不能再用。
      unawaited(FushiDicts.schedule(const EngineLoadSpec()));
      expect(TokenizationService.peek(sentence), isNull);

      // 换代之前发出的在飞分词不给换代之后的同句调用复用。
      await loadEngine(spec());
      final Future<List<String>> inFlight = TokenizationService.words(sentence);
      unawaited(FushiDicts.schedule(const EngineLoadSpec()));
      final Future<List<String>> after = TokenizationService.words(sentence);
      expect(identical(inFlight, after), isFalse);
      await inFlight;
      final List<String> unsegmented = await after;
      expect(unsegmented.join(), sentence);
      expect(
        unsegmented,
        hasLength(sentence.length),
        reason: '空集合下逐码元：拿到的是新一代的结果',
      );
    });

    test('命令在飞时销毁重装：在飞的那条照样拿到正确结果', () async {
      await loadEngine(spec());
      for (int round = 0; round < 5; round++) {
        final Future<List<int>?> f = lengthsOf(text);
        await loadEngine(spec());
        expect(await f, syncLengths, reason: 'round $round');
      }
    });

    test('引擎里没有装任何集合：内容命令返回 null / 0，不抛', () async {
      await FushiDicts.disposeInstance();
      expect(
        await FushiDicts.tokenize(<String>[text], withReadings: true),
        isNull,
      );
      expect(await FushiDicts.matchedLength(text), 0);
      expect(
        await FushiDicts.lookup(
          FushiLookupRequest(
            text: text.substring(0, 4),
            maxResults: 4,
            scanLength: FushiDicts.defaultScanLength,
          ),
        ),
        isNull,
      );
      expect(FushiDicts.snapshot.isLoaded, isFalse);
    });

    test('释放映射完成时文件可覆盖（BUG-1756）；之前发出的命令先跑完', () async {
      final File mapped = File('$dictDir/key.index');
      final List<int> bytes = mapped.readAsBytesSync();
      await loadEngine(spec());
      final Future<List<int>?> inFlight = lengthsOf(text);
      await FushiDicts.releaseAllMappings();
      mapped.writeAsBytesSync(bytes); // 映射已解除：覆盖写成功（Windows 上否则 1224）
      expect(await inFlight, syncLengths, reason: '命令按发送顺序执行');
      expect(FushiDicts.snapshot.isLoaded, isFalse);

      await loadEngine(spec());
      final Future<List<int>?> again = lengthsOf(text);
      await FushiDicts.withMappingsReleased(() async {
        mapped.writeAsBytesSync(bytes);
      });
      expect(await again, syncLengths);
    });

    test('作用域内排期 + 查词不会把词典装回引擎；作用域结束后照常结算', () async {
      final File mapped = File('$dictDir/key.index');
      final List<int> bytes = mapped.readAsBytesSync();
      await loadEngine(spec());
      await FushiDicts.withMappingsReleased(() async {
        // 元数据写入在删 / 覆盖途中排期，紧接着一次查词：以前这里就把词典装回来了。
        expect(await FushiDicts.schedule(spec()), isTrue);
        expect(await lengthsOf(text), isNull, reason: '作用域内引擎必须保持为空');
        expect((await FushiDicts.loadPendingAsync()).isLoaded, isFalse);
        mapped.writeAsBytesSync(bytes); // Windows：装回来的话这里撞 1224
      });
      // 作用域结束：待装的那份还在，下一条内容命令把它装上。
      expect(await lengthsOf(text), syncLengths);
      expect(FushiDicts.snapshot.termDictionaryPaths, <String>[dictDir]);
    });

    test('只排期不装载；并发的等待拿到同一次装载；相等的 spec 不再排期', () async {
      await FushiDicts.disposeInstance();
      expect(await FushiDicts.schedule(spec()), isTrue);
      // 只登记：宿主看到的快照仍是「没装」。
      expect(FushiDicts.snapshot.isLoaded, isFalse);
      final List<EngineSnapshot> loaded = await Future.wait(
        <Future<EngineSnapshot>>[
          FushiDicts.loadPendingAsync(),
          FushiDicts.loadPendingAsync(),
        ],
      );
      expect(loaded[0].serial, loaded[1].serial, reason: '只装了一次');
      expect(loaded[0].termDictionaryPaths, <String>[dictDir]);
      expect(FushiDicts.snapshot.serial, loaded[0].serial);
      expect(await FushiDicts.schedule(spec()), isFalse, reason: '与已装的那份相等');
      // 内容版本变了（同名词典重导入）：路径相同也重装。
      expect(
        await FushiDicts.schedule(
          EngineLoadSpec(
            termPaths: <String>[dictDir],
            contentStamps: <String, String>{dictDir: 'blobs.bin:1:1'},
          ),
        ),
        isTrue,
      );
      expect(
        (await FushiDicts.loadPendingAsync()).serial,
        isNot(loaded[0].serial),
      );
    });

    test('连续排期只装最后一份；释放 / 销毁连待装的一起丢', () async {
      await FushiDicts.disposeInstance();
      // 批量写入逐本排期：中间那些集合（这里是装了会抛的假路径）从没被装过。
      for (int i = 0; i < 50; i++) {
        unawaited(
          FushiDicts.schedule(
            EngineLoadSpec(termPaths: <String>['/nonexistent/$i']),
          ),
        );
      }
      unawaited(FushiDicts.schedule(spec()));
      final EngineSnapshot loaded = await FushiDicts.loadPendingAsync();
      expect(loaded.termDictionaryPaths, <String>[dictDir]);

      // 删词典目录前释放映射：待装的留着的话，删完后任何一次查词都会把「含已删
      // 词典」的那份装回引擎。
      unawaited(FushiDicts.schedule(const EngineLoadSpec()));
      await FushiDicts.releaseAllMappings();
      expect((await FushiDicts.loadPendingAsync()).isLoaded, isFalse);
      unawaited(FushiDicts.schedule(spec()));
      await FushiDicts.disposeInstance();
      expect((await FushiDicts.loadPendingAsync()).isLoaded, isFalse);
    });

    test('宿主派生 spec 期间发起的命令先等派生落定', () async {
      await FushiDicts.disposeInstance();
      final Completer<void> derived = Completer<void>();
      FushiDicts.noteSpecDerivation(derived.future);
      bool settled = false;
      final Future<List<int>?> query = lengthsOf(text).then((List<int>? v) {
        settled = true;
        return v;
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(settled, isFalse, reason: '派生没落定，查词不能拿旧集合先走');
      unawaited(FushiDicts.schedule(spec()));
      derived.complete();
      expect(await query, syncLengths);
    });

    test('TokenizationService：同一句只算一次；引擎换集合后失效', () async {
      await loadEngine(spec());
      final String sentence = text.substring(0, 40);
      expect(TokenizationService.peek(sentence), isNull);
      final List<String> first = await TokenizationService.words(sentence);
      expect(first.join(), sentence);
      expect(first.length, lessThan(sentence.length), reason: '切出了词');
      expect(
        identical(TokenizationService.peek(sentence), first),
        isTrue,
        reason: '命中每句缓存，不再发命令',
      );
      // 换成空集合：旧切分不能再用。
      unawaited(FushiDicts.schedule(const EngineLoadSpec()));
      await FushiDicts.loadPendingAsync();
      expect(TokenizationService.peek(sentence), isNull);
    });
  });

  _backgroundLookupGroup();
  _redirectFlagMigrationGroup();
}

/// [FushiDicts.ensureRedirectFlags]：存量词典补写 redirect_glossary.flag。真原生库，
/// 缺库直接失败（需要带 `fushidicts_ensure_redirect_flag` 导出的新库）。
void _redirectFlagMigrationGroup() {
  group('redirect 标记迁移（真原生库）', () {
    // 可空而非 late：缺库时 setUpAll 第一行就失败，tearDownAll 照样会跑，读未初始化的
    // late 会抛 LateInitializationError，把真正的失败原因（缺库）盖在后面。
    Directory? root;
    late String withRedirect;
    late String plain;

    String row(String expr, Object glossary) =>
        jsonEncode(<Object>[expr, '', '', '', 0, glossary, 0, '']);

    Future<String> importBank(String title, List<String> rows) async {
      final Archive archive = Archive();
      void add(String name, String content) {
        final List<int> bytes = utf8.encode(content);
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
      }

      add('index.json', '{"title":"$title","format":3,"revision":"1"}');
      add('term_bank_1.json', '[${rows.join(',')}]');
      final String base = root!.path;
      final File zip = File('$base/$title.zip')
        ..writeAsBytesSync(ZipEncoder().encode(archive)!);
      final FushiImportResult imported = await FushiDicts.importDictionary(
        zip.path,
        '$base/out',
      );
      expect(imported.success, isTrue, reason: imported.error);
      return '$base/out/${imported.title}';
    }

    File flagOf(String dir) => File('$dir/redirect_glossary.flag');

    setUpAll(() async {
      root = Directory.systemTemp.createTempSync('fushi_redirect_flag');
      withRedirect = await importBank('RedirectDict', <String>[
        row('instead of somebody', <String>['definition']),
        row('instead of', <Object>[
          <Object>[
            'instead of somebody',
            <String>['Redirected from instead of'],
          ],
        ]),
      ]);
      plain = await importBank('PlainDict', <String>[
        row('instead', <String>['definition']),
      ]);
    });

    tearDownAll(() {
      try {
        root?.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录清理失败不影响结论。
      }
    });

    test('缺标记的存量词典被补写；已有有效标记的不重写', () async {
      final int redirectSize = File('$withRedirect/blobs.bin').lengthSync();
      final int plainSize = File('$plain/blobs.bin').lengthSync();
      // 模拟导入端还不写标记时代的存量词典。
      flagOf(withRedirect).deleteSync();
      flagOf(plain).deleteSync();

      final FushiRedirectFlagReport first =
          await FushiDicts.ensureRedirectFlags(<String>[
            withRedirect,
            plain,
            '${root!.path}/out/NoSuchDict',
          ]);
      expect(first.results, <String, int>{
        withRedirect: 1,
        plain: 0,
      }, reason: '不存在的目录跳过，不进结果');
      expect(first.deferred, isEmpty);
      // 第三列是判据版本（redirect_glossary.hpp kFlagCriterion，BUG-5272 起为 2）。
      expect(flagOf(withRedirect).readAsStringSync(), '1 $redirectSize 2\n');
      expect(flagOf(plain).readAsStringSync(), '0 $plainSize 2\n');

      final DateTime stamp = flagOf(withRedirect).lastModifiedSync();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final FushiRedirectFlagReport second =
          await FushiDicts.ensureRedirectFlags(<String>[withRedirect]);
      expect(second.results, <String, int>{withRedirect: 1});
      expect(
        flagOf(withRedirect).lastModifiedSync(),
        stamp,
        reason: '已有与 blobs.bin 大小一致的标记：原生侧直接读，不重扫、不重写',
      );
    });

    test('与删 / 覆盖词典串行：作用域等在跑的扫描结束；作用域内不开新扫描', () async {
      flagOf(withRedirect).deleteSync();
      bool scanDone = false;
      final Future<FushiRedirectFlagReport> scanning =
          FushiDicts.ensureRedirectFlags(<String>[withRedirect]).then((
            FushiRedirectFlagReport r,
          ) {
            scanDone = true;
            return r;
          });
      // 扫描命令先发、释放映射后发：引擎按顺序处理，进作用域前等在跑的扫描归还。
      expect(scanDone, isFalse);
      await FushiDicts.withMappingsReleased(() async {
        expect(
          flagOf(withRedirect).existsSync(),
          isTrue,
          reason: '作用域开始前在跑的扫描必须已经结束（账本等到了它）',
        );
        final FushiRedirectFlagReport inside =
            await FushiDicts.ensureRedirectFlags(<String>[withRedirect, plain]);
        expect(inside.results, isEmpty);
        expect(inside.deferred, <String>[
          withRedirect,
          plain,
        ], reason: '删 / 覆盖进行中不开始新的扫描');
      });
      expect((await scanning).results, <String, int>{withRedirect: 1});
    });
  });
}

/// 后台查词（[FushiDicts.lookupInBackground]）在真原生库上的端到端：结果与旧的
/// UI isolate 同步路径逐字段相同、引擎换实例后后台缓存失效、在飞查询与重载并发、
/// 同 lane 未开始的请求被取代、释放映射要等后台查词归还句柄。
///
/// 缺原生库直接失败：查词热路径整个搬进了后台，这组没跑就等于后台路径完全没验证过。
void _backgroundLookupGroup() {
  group('后台查词（真原生库）', () {
    // 可空而非 late：同上一组，缺库时 tearDownAll 不能再抛 LateInitializationError。
    Directory? root;
    late String dictA;
    late String dictB;
    late String kanjiDict;

    Future<String> importDict(String title, Map<String, Object> banks) async {
      final Archive archive = Archive();
      void add(String name, String content) {
        final List<int> bytes = utf8.encode(content);
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
      }

      add(
        'index.json',
        jsonEncode(<String, Object>{
          'title': title,
          'format': 3,
          'revision': '1',
        }),
      );
      banks.forEach((String name, Object rows) => add(name, jsonEncode(rows)));
      final String base = root!.path;
      final File zip = File('$base/$title.zip')
        ..writeAsBytesSync(ZipEncoder().encode(archive)!);
      final FushiImportResult imported = await FushiDicts.importDictionary(
        zip.path,
        '$base/out',
      );
      expect(imported.success, isTrue, reason: imported.error);
      return '$base/out/${imported.title}';
    }

    List<Object> term(
      String expression,
      String reading,
      String rules,
      String gloss,
    ) => <Object>[
      expression,
      reading,
      'n',
      rules,
      0,
      <String>[gloss],
      0,
      '',
    ];

    /// 同步参照与引擎 isolate 装同一套。
    Future<void> loadAll() async {
      EngineUnderTest.load(
        termPaths: <String>[dictA, dictB],
        kanjiPaths: <String>[kanjiDict],
      );
      await loadEngine(
        EngineLoadSpec(
          termPaths: <String>[dictA, dictB],
          kanjiPaths: <String>[kanjiDict],
        ),
      );
    }

    /// 同步参照：当前 isolate 上同步 lookup（同一排除集）→ 汉字桶 →
    /// [buildLookupDocument]。后台 isolate 跑的是同一个构建器，结果必须逐字段相同。
    DictionarySearchResult? syncReference(FushiLookupRequest r) {
      final List<FushiKanjiResult> kanji = r.includeKanji
          ? EngineUnderTest.instance.queryKanji(r.text)
          : const <FushiKanjiResult>[];
      final List<FushiLookupResult> ffi = EngineUnderTest.instance.lookup(
        r.text,
        maxResults: r.maxResults,
        scanLength: r.scanLength,
        excludedDictionaries: r.hiddenDictionaries,
      );
      final LookupDocument document = buildLookupDocument(
        results: ffi,
        maximumTerms: r.maxResults,
        dictionaryOrder: r.dictionaryOrder,
        kanji: kanji,
      );
      return document.isEmpty
          ? null
          : DictionarySearchResult.ofDocument(
              searchTerm: r.text,
              document: document,
            );
    }

    void expectSameResult(
      DictionarySearchResult? actual,
      DictionarySearchResult? expected,
      String reason,
    ) {
      if (expected == null) {
        expect(actual, isNull, reason: reason);
        return;
      }
      expect(actual, isNotNull, reason: reason);
      // toJson 覆盖 searchTerm / bestLength / truncated / headwordCount /
      // scrollPosition / 每条 entry 的全部字段（含 extra）/ 汉字结果。
      expect(actual!.toJson(), expected.toJson(), reason: reason);
      expect(
        actual.document.toPopupJson(),
        expected.document.toPopupJson(),
        reason: reason,
      );
      expect(actual.entries.length, expected.entries.length, reason: reason);
    }

    setUpAll(() async {
      await FushiDicts.preloadTransformsFrom(
        (String key) => File('../../fushi/$key').readAsString(),
      );
      root = Directory.systemTemp.createTempSync('fushi_bg_lookup');
      dictA = await importDict('BgLookupA', <String, Object>{
        'term_bank_1.json': <Object>[
          term('食べる', 'たべる', 'v1', 'to eat (A)'),
          term('漢', 'かん', '', 'han (A)'),
          term('漢字', 'かんじ', '', 'kanji (A)'),
          for (int i = 0; i < 12; i++) term('語$i', 'ご', '', 'word $i (A)'),
          // 中文简繁回落：只有繁體词头。
          term('頭髮', 'tóufà', '', 'hair (A)'),
          term('我', 'wǒ', '', 'I (A)'),
          term('我們', 'wǒmen', '', 'we (A)'),
          // 扫描窗口（反馈 ezCjUoU2QM）：20 个码点的词头，出厂窗口 16 够不着。
          term(kLongHeadword, 'ながい', '', 'long (A)'),
        ],
      });
      dictB = await importDict('BgLookupB', <String, Object>{
        'term_bank_1.json': <Object>[
          term('食べる', 'たべる', 'v1', 'eat (B)'),
          term('漢字', 'かんじ', '', 'kanji (B)'),
        ],
      });
      kanjiDict = await importDict('BgLookupKanji', <String, Object>{
        'kanji_bank_1.json': <Object>[
          <Object>[
            '漢',
            'カン',
            'から',
            '',
            <String>['China'],
            <String, String>{},
          ],
          <Object>[
            '字',
            'ジ',
            'あざ',
            '',
            <String>['letter'],
            <String, String>{},
          ],
        ],
      });
      await loadAll();
    });

    tearDownAll(() async {
      TransformDescriptionCatalog.clear();
      EngineUnderTest.dispose();
      await FushiDicts.shutdown();
      try {
        root?.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录清理失败不影响结论。
      }
    });

    setUp(() async {
      TransformDescriptionCatalog.clear();
      await loadAll();
    });

    test('后台结果与旧同步路径逐字段相同，且在命名的后台 isolate 上算', () async {
      final List<({String text, bool kanji})> queries =
          <({String text, bool kanji})>[
            (text: '食べた', kanji: false),
            (text: '食べる', kanji: false),
            (text: '漢', kanji: true),
            (text: '字', kanji: true), // 只有汉字桶命中：纯汉字结果
            (text: '漢字を読むのは楽しいですがとても難しいです', kanji: false),
            (text: '語1', kanji: false),
            (text: 'ないない', kanji: false), // 无结果
          ];
      final List<({Set<String> hidden, List<String> order})> settings =
          <({Set<String> hidden, List<String> order})>[
            (hidden: const <String>{}, order: const <String>[]),
            (
              hidden: const <String>{'BgLookupB'},
              order: const <String>['BgLookupA', 'BgLookupB'],
            ),
            (
              hidden: const <String>{},
              order: const <String>['BgLookupB', 'BgLookupA'],
            ),
            (
              hidden: const <String>{'BgLookupA', 'BgLookupB'},
              order: const <String>[],
            ),
          ];
      for (final query in queries) {
        for (final setting in settings) {
          for (final int max in <int>[1, 10]) {
            final FushiLookupRequest request = FushiLookupRequest(
              text: query.text,
              maxResults: max,
              scanLength: FushiDicts.defaultScanLength,
              includeKanji: query.kanji,
              hiddenDictionaries: setting.hidden,
              dictionaryOrder: setting.order,
            );
            final String reason =
                '${query.text} max=$max hidden=${setting.hidden} order=${setting.order}';
            final FushiLookupOutcome outcome = (await FushiDicts.lookup(
              request,
            ))!;
            final DictionarySearchResult? expected = syncReference(request);
            expectSameResult(outcome.result, expected, reason);
            expect(outcome.superseded, isFalse);
          }
        }
      }
      expect(debugLastEngineIsolate, kDictEngineIsolateName);
    });

    test('中文简繁回落：flag 经 FFI 到引擎，后台与同步同口径，关着时不命中', () async {
      List<String> words(List<FushiLookupResult> rs) =>
          rs.map((FushiLookupResult r) => r.term.expression).toList();

      final List<FushiLookupResult> on = EngineUnderTest.instance.lookup(
        '头发很长',
        maxResults: 10,
        chineseSimpToTrad: true,
      );
      // 一简多繁：发 → 發 / 髮，只取首选项会拼成不存在的「頭發」。
      expect(words(on), contains('頭髮'));
      expect(
        on
            .firstWhere((FushiLookupResult r) => r.term.expression == '頭髮')
            .matched,
        '头发',
      );
      expect(
        words(EngineUnderTest.instance.lookup('头发很长', maxResults: 10)),
        isNot(contains('頭髮')),
      );
      // 「我」原样就能命中，但更长的「我們」要排第一：回落不是零结果才触发。
      expect(
        EngineUnderTest.instance
            .lookup('我们是', maxResults: 10, chineseSimpToTrad: true)
            .first
            .term
            .expression,
        '我們',
      );
      // 带词频选项时同样认 flag（选项与 flag 一起走 with_flags 导出）。
      expect(
        words(
          EngineUnderTest.instance.lookup(
            '头发',
            maxResults: 10,
            frequencyOrder: FushiLookupFrequencyOrder.disabled,
            chineseSimpToTrad: true,
          ),
        ),
        contains('頭髮'),
      );

      for (final bool zh in <bool>[true, false]) {
        final FushiLookupRequest request = FushiLookupRequest(
          text: '头发很长',
          maxResults: 10,
          scanLength: FushiDicts.defaultScanLength,
          chineseSimpToTrad: zh,
        );
        final FushiLookupOutcome outcome = (await FushiDicts.lookup(request))!;
        final List<FushiLookupResult> sync = EngineUnderTest.instance.lookup(
          '头发很长',
          maxResults: 10,
          chineseSimpToTrad: zh,
        );
        final DictionarySearchResult? expected = sync.isEmpty
            ? null
            : DictionarySearchResult.ofDocument(
                searchTerm: request.text,
                document: buildLookupDocument(results: sync, maximumTerms: 10),
              );
        expect(
          outcome.result?.entries.map((e) => e.word).toList() ?? <String>[],
          expected?.entries.map((e) => e.word).toList() ?? <String>[],
          reason: 'zh=$zh',
        );
        expect(
          outcome.result?.entries.any((e) => e.word == '頭髮') ?? false,
          zh,
          reason: 'zh=$zh',
        );
      }
    });

    // 隐藏词典进引擎当排除集：同步参照也带同一排除集，全隐藏时引擎无结果、popupJson 为 null。
    test('popupOnly 与同步路径同口径（popupJson + 排除隐藏词典后的 bestLength）', () async {
      for (final String text in <String>['食べた', '漢字を', 'ないない']) {
        for (final Set<String> hidden in <Set<String>>[
          const <String>{},
          const <String>{'BgLookupA', 'BgLookupB'},
        ]) {
          final List<FushiLookupResult> ffi = EngineUnderTest.instance.lookup(
            text,
            maxResults: 10,
            excludedDictionaries: hidden,
          );
          final FushiLookupOutcome outcome = (await FushiDicts.lookup(
            FushiLookupRequest(
              text: text,
              maxResults: 10,
              scanLength: FushiDicts.defaultScanLength,
              popupOnly: true,
              hiddenDictionaries: hidden,
            ),
          ))!;
          expect(outcome.result, isNull);
          if (ffi.isEmpty) {
            expect(outcome.popupJson, isNull, reason: text);
            continue;
          }
          expect(
            outcome.popupJson,
            buildLookupDocument(results: ffi, maximumTerms: 10).toPopupJson(),
            reason: text,
          );
          int best = 0;
          for (final FushiLookupResult r in ffi) {
            if (r.matched.length > best) best = r.matched.length;
          }
          expect(outcome.bestLength, best, reason: text);
        }
      }
    });

    test('界面语言译文同步到后台：变形标签与 UI isolate 上同口径翻译', () async {
      final List<FushiLookupResult> ffi = EngineUnderTest.instance.lookup(
        '食べた',
        maxResults: 10,
      );
      final FushiTransformGroup step = ffi
          .expand((FushiLookupResult r) => r.trace)
          .firstWhere((FushiTransformGroup t) => t.description.isNotEmpty);
      TransformDescriptionCatalog.apply(
        localeTag: 'zz',
        translations: <String, String>{step.description: '译文-XLATED'},
      );
      const FushiLookupRequest request = FushiLookupRequest(
        text: '食べた',
        maxResults: 10,
        scanLength: FushiDicts.defaultScanLength,
      );
      final FushiLookupOutcome outcome = (await FushiDicts.lookup(request))!;
      expect(outcome.result!.document.toPopupJson(), contains('译文-XLATED'));
      expectSameResult(outcome.result, syncReference(request), 'translated');

      TransformDescriptionCatalog.clear();
      final FushiLookupOutcome cleared = (await FushiDicts.lookup(request))!;
      expect(
        cleared.result!.document.toPopupJson(),
        isNot(contains('译文-XLATED')),
        reason: '换回英文后后台必须跟上',
      );
    });

    test('扫描窗口（反馈 ezCjUoU2QM）：长词头只在窗口够长时命中，查词 / 匹配长度 / 分词同口径', () async {
      expect(kLongHeadword.runes.length, 20);
      const String text = '${kLongHeadword}です';
      final int Function() saved = FushiDicts.scanLengthReader;
      addTearDown(() => FushiDicts.scanLengthReader = saved);
      bool hasLong(FushiLookupOutcome? o) =>
          (o?.result?.entries ?? const <DictionaryEntry>[]).any(
            (DictionaryEntry e) => e.word == kLongHeadword,
          );

      FushiDicts.scanLengthReader = () => FushiDicts.defaultScanLength;
      expect(
        EngineUnderTest.instance.matchedLength(text),
        isNot(kLongHeadword.length),
      );
      expect(
        EngineUnderTest.instance
            .tokenize(text, withReadings: false)
            .lengths
            .first,
        isNot(kLongHeadword.length),
      );
      expect(
        hasLong(
          await FushiDicts.lookup(
            const FushiLookupRequest(
              text: text,
              maxResults: 10,
              scanLength: FushiDicts.defaultScanLength,
            ),
          ),
        ),
        isFalse,
      );

      // 设置调大：同步匹配长度、同步 / 后台分词都读装配点，后台查词读请求里的值。
      FushiDicts.scanLengthReader = () => 24;
      expect(FushiDicts.scanLength, 24);
      expect(
        EngineUnderTest.instance.matchedLength(text),
        kLongHeadword.length,
      );
      expect(
        EngineUnderTest.instance
            .tokenize(text, withReadings: false)
            .lengths
            .first,
        kLongHeadword.length,
      );
      final List<({List<int> lengths, List<String> readings})>? bg =
          await FushiDicts.tokenize(<String>[text], withReadings: true);
      expect(bg![0].lengths.first, kLongHeadword.length);
      expect(bg[0].readings.first, 'ながい');
      final FushiLookupOutcome wide = (await FushiDicts.lookup(
        const FushiLookupRequest(text: text, maxResults: 10, scanLength: 24),
      ))!;
      expect(wide.ffiCacheHit, isFalse, reason: '窗口不同不得命中出厂窗口下的缓存');
      expect(hasLong(wide), isTrue);
      expect(wide.result!.bestLength, kLongHeadword.length);

      // 越界的偏好值不外泄到引擎。
      FushiDicts.scanLengthReader = () => 1000;
      expect(FushiDicts.scanLength, FushiDicts.maxScanLength);
      FushiDicts.scanLengthReader = () => 0;
      expect(FushiDicts.scanLength, FushiDicts.minScanLength);
    });

    test('后台缓存：同窗口命中；引擎换实例（词典变更）后失效', () async {
      const String head = '漢字を読むのは楽しいですがとても';
      expect(head.runes.length, 16);
      final FushiLookupOutcome first = (await FushiDicts.lookup(
        const FushiLookupRequest(
          text: '$head難しい',
          maxResults: 10,
          scanLength: FushiDicts.defaultScanLength,
        ),
      ))!;
      expect(first.ffiCacheHit, isFalse);
      final FushiLookupOutcome sameWindow = (await FushiDicts.lookup(
        const FushiLookupRequest(
          text: '$head難しくない',
          maxResults: 10,
          scanLength: FushiDicts.defaultScanLength,
        ),
      ))!;
      expect(sameWindow.ffiCacheHit, isTrue, reason: '前 17 码点相同：引擎结果相同，命中后台缓存');
      expect(
        sameWindow.result!.searchTerm,
        '$head難しくない',
        reason: '结果里的 searchTerm 仍是本次的完整查询串',
      );
      expectSameResult(
        sameWindow.result,
        syncReference(
          const FushiLookupRequest(
            text: '$head難しくない',
            maxResults: 10,
            scanLength: FushiDicts.defaultScanLength,
          ),
        ),
        'window hit',
      );
      final FushiLookupOutcome biggerMax = (await FushiDicts.lookup(
        const FushiLookupRequest(
          text: '$head難しい',
          maxResults: 11,
          scanLength: FushiDicts.defaultScanLength,
        ),
      ))!;
      expect(biggerMax.ffiCacheHit, isFalse, reason: '上限不同不得命中（load-more）');

      // 词典变更：卸掉 A。旧实例里缓存的「漢 → han (A)」一条都不能再用。
      const FushiLookupRequest han = FushiLookupRequest(
        text: '漢字',
        maxResults: 10,
        scanLength: FushiDicts.defaultScanLength,
      );
      final FushiLookupOutcome before = (await FushiDicts.lookup(han))!;
      expect(
        before.result!.entries.map((DictionaryEntry e) => e.dictionaryName),
        contains('BgLookupA'),
      );
      EngineUnderTest.load(termPaths: <String>[dictB]);
      unawaited(
        FushiDicts.schedule(EngineLoadSpec(termPaths: <String>[dictB])),
      );
      final FushiLookupOutcome after = (await FushiDicts.lookup(han))!;
      expect(after.ffiCacheHit, isFalse);
      expect(
        after.result!.entries.map((DictionaryEntry e) => e.dictionaryName),
        everyElement('BgLookupB'),
      );
      expectSameResult(after.result, syncReference(han), 'after reload');
    });

    test('查询在飞时重载（旧实例 dispose）结果照样正确', () async {
      const FushiLookupRequest request = FushiLookupRequest(
        text: '食べた',
        maxResults: 10,
        scanLength: FushiDicts.defaultScanLength,
      );
      final DictionarySearchResult? expected = syncReference(request);
      for (int round = 0; round < 5; round++) {
        final Future<FushiLookupOutcome?> inFlight = FushiDicts.lookup(request);
        await loadAll();
        expectSameResult((await inFlight)!.result, expected, 'round $round');
      }
    });

    test('同 lane：未开始的旧请求被取代，在跑的与最新的照常返回', () async {
      final Future<FushiLookupOutcome?> running = FushiDicts.lookup(
        const FushiLookupRequest(
          text: '食べた',
          maxResults: 10,
          scanLength: FushiDicts.defaultScanLength,
          supersedeLane: 'hover',
        ),
      );
      final Future<FushiLookupOutcome?> stale = FushiDicts.lookup(
        const FushiLookupRequest(
          text: '漢字',
          maxResults: 10,
          scanLength: FushiDicts.defaultScanLength,
          supersedeLane: 'hover',
        ),
      );
      final Future<FushiLookupOutcome?> other = FushiDicts.lookup(
        const FushiLookupRequest(
          text: '語1',
          maxResults: 10,
          scanLength: FushiDicts.defaultScanLength,
        ),
      );
      final Future<FushiLookupOutcome?> latest = FushiDicts.lookup(
        const FushiLookupRequest(
          text: '食べる',
          maxResults: 10,
          scanLength: FushiDicts.defaultScanLength,
          supersedeLane: 'hover',
        ),
      );
      final FushiLookupOutcome staleOutcome = (await stale)!;
      expect(staleOutcome.superseded, isTrue);
      expect(staleOutcome.result, isNull);
      expect((await running)!.result!.searchTerm, '食べた');
      expect((await latest)!.result!.searchTerm, '食べる');
      expect(
        (await other)!.result!.searchTerm,
        '語1',
        reason: '没声明 lane 的请求不会被取代',
      );
    });

    test('销毁后查词返回 null；isolate 关停后补发最后一份 spec、照常查词', () async {
      const FushiLookupRequest request = FushiLookupRequest(
        text: '漢字',
        maxResults: 10,
        scanLength: FushiDicts.defaultScanLength,
      );
      await FushiDicts.disposeInstance();
      expect(await FushiDicts.lookup(request), isNull);

      await loadAll();
      expect((await FushiDicts.lookup(request))!.result, isNotNull);
    });

    test('释放映射完成时文件可覆盖；之前发出的查词先跑完（BUG-1756）', () async {
      final File mapped = File('$dictA/key.index');
      final List<int> bytes = mapped.readAsBytesSync();
      EngineUnderTest.dispose();
      const FushiLookupRequest request = FushiLookupRequest(
        text: '食べた',
        maxResults: 10,
        scanLength: FushiDicts.defaultScanLength,
      );
      final Future<FushiLookupOutcome?> inFlight = FushiDicts.lookup(request);
      await FushiDicts.releaseAllMappings();
      mapped.writeAsBytesSync(bytes); // 映射已解除：覆盖写成功
      final FushiLookupOutcome? first = await inFlight;
      // 查词走「最后输入为准」的调度：要么在释放前跑完，要么被作废，不会卡住。
      expect(first == null || first.superseded || first.result != null, isTrue);

      await loadAll();
      EngineUnderTest.dispose();
      final Future<FushiLookupOutcome?> again = FushiDicts.lookup(request);
      await FushiDicts.withMappingsReleased(() async {
        mapped.writeAsBytesSync(bytes);
      });
      await again;
    });
  });
}
