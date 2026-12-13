import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/engine_testing.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

import 'headword_browse_native_test.dart' show buildMdx;

/// MDX 头部 `StripKey="Yes"`：MDict 比较键时忽略标点与空白（`KeyCaseSensitive="No"`
/// 时再不分大小写）。ジーニアス英和 第6版（G6.EJ）的 Ph.D. / U.S. 只以 `, Ph.D.` /
/// `PhD, Ph.D.` / `, U.S.` / `US, U.S.` 这类键出现，MDict 靠这条规则查得到；引擎此前按
/// 原键精确匹配，查 `Ph.D.` 只命中 `Ph.` / `Ph`。
///
/// 真原生引擎：Dart 现场拼 MDX（同 headword_browse_native_test 的容器）→ 原生导入 →
/// 装载 → 查词。没声明 StripKey 的同内容词典行为不变（对照组）。fushidicts_ffi 动态库是
/// 硬依赖，缺库直接失败、不 skip。
void main() {
  late Directory root;

  const List<(String, String)> entries = <(String, String)>[
    (', Ph.D.', '<div>PHD-ABBR-BODY</div>'),
    (', U.S.', '<div>US-BODY</div>'),
    ('P.h.D.', '<div>PHD-BODY</div>'),
    ('PhD', '<div>PHD-BODY</div>'),
    ('Ph', '<div>PH-BODY</div>'),
    ('US, U.S.', '<div>US-BODY</div>'),
    ('dog', '<div>DOG-BODY</div>'),
  ];

  Future<String> importMdx(
    String title,
    String headerAttrs, {
    List<(String, String)> withEntries = entries,
  }) async {
    final File mdx = File('${root.path}/$title.mdx')
      ..writeAsBytesSync(
        buildMdx(title, withEntries, extraHeaderAttrs: headerAttrs),
      );
    final FushiImportResult r = await FushiDicts.importDictionary(
      mdx.path,
      '${root.path}/out',
    );
    expect(r.success, isTrue, reason: r.error);
    return '${root.path}/out/${r.title}';
  }

  setUpAll(() async {
    await FushiDicts.preloadTransformsFrom(
      (String key) => File('../../fushi/$key').readAsString(),
    );
    root = Directory.systemTemp.createTempSync('fushi_mdx_strip_key');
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

  List<FushiLookupResult> lookup(String dir, String text) {
    EngineUnderTest.load(termPaths: <String>[dir]);
    return EngineUnderTest.instance.lookup(text, scanLength: 16);
  }

  List<String> heads(List<FushiLookupResult> rs) => <String>[
    for (final FushiLookupResult r in rs) '${r.matched}=>${r.term.expression}',
  ];

  test('MDX StripKey: 忽略标点空白与大小写比较键，Ph.D. / U.S. 命中', () async {
    final String dir = await importMdx(
      'StripKeyFixture',
      ' Stripkey="Yes" KeyCaseSensitive="No"',
    );

    final List<FushiLookupResult> phd = lookup(dir, 'Ph.D.');
    // 整串 Ph.D. 命中；键里标点少的排前（PhD 先于 `, Ph.D.`）；同一 blob 只出一份：
    // `P.h.D.` 与 `PhD` 共用释义，留标点最少的 `PhD`。
    expect(
      heads(phd).where((String h) => h.startsWith('Ph.D.=>')).toList(),
      <String>['Ph.D.=>PhD', 'Ph.D.=>, Ph.D.'],
      reason: heads(phd).toString(),
    );
    expect(phd.first.matched, 'Ph.D.', reason: heads(phd).toString());

    final List<FushiLookupResult> us = lookup(dir, 'U.S. Army');
    expect(
      heads(us).where((String h) => h.startsWith('U.S.=>')),
      isNotEmpty,
      reason: heads(us).toString(),
    );

    // 不分大小写（KeyCaseSensitive="No"）。
    expect(
      heads(lookup(dir, 'ph.d.')).where((String h) => h.startsWith('ph.d.=>')),
      isNotEmpty,
    );

    // 原样命中排第一；与它共用释义的 StripKey 命中（P.h.D.）不重复出现。
    final List<FushiLookupResult> exact = lookup(dir, 'PhD');
    expect(
      heads(exact).where((String h) => h.startsWith('PhD=>')).toList(),
      <String>['PhD=>PhD', 'PhD=>, Ph.D.'],
      reason: heads(exact).toString(),
    );

    // 结果里的查询词（显示 / 历史）：StripKey 下 `dog.` 比较时忽略句点、整串匹配到
    // `dog`，句点并没有被词头用上，记 `dog`；`Ph.D.` 的词头 `, Ph.D.` 用上了，记原样。
    unawaited(FushiDicts.schedule(EngineLoadSpec(termPaths: <String>[dir])));
    await FushiDicts.loadPendingAsync();
    Future<String?> searchTermOf(String raw) async {
      final FushiLookupOutcome? outcome = await FushiDicts.lookup(
        FushiLookupRequest(
          text: prepareLookupText(raw).term,
          maxResults: 16,
          scanLength: 16,
        ),
      );
      return outcome?.result?.searchTerm;
    }

    expect(await searchTermOf('dog.'), 'dog');
    expect(await searchTermOf('Ph.D.'), 'Ph.D.');
  });

  test('KeyCaseSensitive="No"：大小写与查询一致的键排前（Mr. → Mr 先于 MR），两者都找得到', () async {
    final String dir = await importMdx(
      'CaseRankFixture',
      ' Stripkey="Yes" KeyCaseSensitive="No"',
      // 条目别太少：极小的 key / record block 压缩后可能恰好与原长相等，读侧会把它当成
      // 未压缩块。
      withEntries: const <(String, String)>[
        ('MR', '<div>MR-BODY MR-BODY MR-BODY MR-BODY</div>'),
        (
          'Mr',
          '<div>MR-TITLE-BODY MR-TITLE-BODY MR-TITLE-BODY MR-TITLE-BODY</div>',
        ),
        (
          'mr',
          '<div>MR-LOWER-BODY MR-LOWER-BODY MR-LOWER-BODY MR-LOWER-BODY</div>',
        ),
        ('Mrs', '<div>MRS-BODY MRS-BODY MRS-BODY MRS-BODY</div>'),
        ('Ms', '<div>MS-BODY MS-BODY MS-BODY MS-BODY</div>'),
        ('dog', '<div>DOG-BODY DOG-BODY DOG-BODY DOG-BODY</div>'),
      ],
    );
    final List<FushiLookupResult> mr = lookup(dir, 'Mr.');
    final List<String> hits = heads(
      mr,
    ).where((String h) => h.startsWith('Mr.=>')).toList();
    expect(hits.first, 'Mr.=>Mr', reason: hits.toString());
    expect(hits.toSet(), <String>{'Mr.=>Mr', 'Mr.=>MR', 'Mr.=>mr'});
    // 查全大写：MR 排第一（原样命中照旧在最前，大小写不同的 StripKey 命中在后）。
    expect(
      heads(lookup(dir, 'MR.')).firstWhere((String h) => h.startsWith('MR.=>')),
      'MR.=>MR',
    );
  });

  // 与 MDict 同一排序形：删 ASCII 非字母数字、转小写，UTF-8 字节序；同形按原键。
  String stripForm(String k) => k
      .replaceAll(RegExp(r'[\x00-\x2f\x3a-\x40\x5b-\x60\x7b-\x7f]'), '')
      .toLowerCase();
  int byBytes(String a, String b) {
    final List<int> x = utf8.encode(a);
    final List<int> y = utf8.encode(b);
    for (int i = 0; i < x.length && i < y.length; i++) {
      if (x[i] != y[i]) return x[i] - y[i];
    }
    return x.length - y.length;
  }

  // 真实词典里成批出现的 `, X.` 式键（G6.EJ 有 5246 个）：按 strip 形排，它们散落在
  // 各字母段里；按原键排，它们全挤在最前面。
  final List<(String, String)> legacyEntries = <(String, String)>[
    for (final String k in <String>[
      ', Ph.D.',
      'PhD',
      ', U.S.',
      'US',
      'dog',
      for (final String c in 'abcefghjkl'.split('')) ...<String>[
        '$c${c}x',
        ', ${c.toUpperCase()}.${c.toUpperCase()}.',
      ],
    ])
      (k, '<div>BODY-$k</div>'),
  ];

  List<(String, String)> sortedBy(int Function(String, String) cmp) =>
      List<(String, String)>.of(legacyEntries)
        ..sort(((String, String) a, (String, String) b) => cmp(a.$1, b.$1));

  // StripKey 词典的键块顺序：strip 形字节序，同形按原键。
  int stripOrder(String a, String b) {
    final int c = byBytes(stripForm(a), stripForm(b));
    return c != 0 ? c : byBytes(a, b);
  }

  // 本功能之前导入的 MDX 没有 mdx_keys.flag，源 .mdx 也不保留（路径没记）。维护流程
  // （FushiDicts.ensureHeadwordIndexes → 原生 ensure_mdx_key_rules）从记录顺序推断：MDX 键块
  // 按头部规则排序，StripKey 词典按「删 ASCII 非字母数字 + 转小写」的形排。
  group('存量 MDX（导入时没留 mdx_keys.flag）经维护流程补记', () {
    Future<String> importLegacy(
      String title,
      String headerAttrs,
      int Function(String, String) order,
    ) async {
      final String dir = await importMdx(
        title,
        headerAttrs,
        withEntries: sortedBy(order),
      );
      // 模拟本功能之前的导入：没有 sidecar。
      File('$dir/mdx_keys.flag').deleteSync();
      return dir;
    }

    test('StripKey 排序的存量词典：补记为 StripKey，重新装载后 Ph.D. 命中', () async {
      final String dir = await importLegacy(
        'LegacyStripFixture',
        ' Stripkey="Yes" KeyCaseSensitive="No"',
        stripOrder,
      );
      // 补记之前：与此前行为相同（按原键精确匹配）。
      expect(
        heads(
          lookup(dir, 'Ph.D.'),
        ).where((String h) => h.startsWith('Ph.D.=>')),
        isEmpty,
      );

      await FushiDicts.ensureHeadwordIndexes(<String>[dir]);
      expect(File('$dir/mdx_keys.flag').readAsStringSync().trim(), '1 0');

      final List<FushiLookupResult> phd = lookup(dir, 'Ph.D.');
      expect(
        heads(phd).where((String h) => h.startsWith('Ph.D.=>')).toList(),
        <String>['Ph.D.=>PhD', 'Ph.D.=>, Ph.D.'],
        reason: heads(phd).toString(),
      );
    });

    test('按原键排序的存量词典：补记为不 strip，行为不变', () async {
      final String dir = await importLegacy(
        'LegacyPlainFixture',
        '',
        (String a, String b) => byBytes(a.toLowerCase(), b.toLowerCase()),
      );
      await FushiDicts.ensureHeadwordIndexes(<String>[dir]);
      expect(File('$dir/mdx_keys.flag').readAsStringSync().trim(), '0 0');
      expect(
        heads(
          lookup(dir, 'Ph.D.'),
        ).where((String h) => h.startsWith('Ph.D.=>')),
        isEmpty,
      );
    });
  });

  // 键比较规则只属于 MDX：其余格式导入时就确定写下「不 strip」，存量词典的键序推断也只在
  // 可能来自 MDX 的词典（v1 记录）上做。词条故意按 StripKey 词典的顺序排——这是从 StripKey
  // MDX 按原序转出来的词典（BUG-6053 报告里的 G6 Yomitan 试转包）的样子，推断若不按来源
  // 门控，就会把它们误判成 StripKey。
  group('非 MDX 词典：键比较规则恒为「不 strip」', () {
    Future<String> importYomitan(String title) async {
      final Archive archive = Archive();
      void add(String name, String content) {
        final List<int> bytes = utf8.encode(content);
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
      }

      add('index.json', '{"title":"$title","format":3,"revision":"1"}');
      add(
        'term_bank_1.json',
        jsonEncode(<Object>[
          for (final (String key, String body) in sortedBy(stripOrder))
            <Object>[
              key,
              '',
              '',
              '',
              0,
              <String>[body],
              0,
              '',
            ],
        ]),
      );
      final File zip = File('${root.path}/$title.zip')
        ..writeAsBytesSync(ZipEncoder().encode(archive)!);
      final FushiImportResult r = await FushiDicts.importDictionary(
        zip.path,
        '${root.path}/out',
      );
      expect(r.success, isTrue, reason: r.error);
      return '${root.path}/out/${r.title}';
    }

    Future<String> importDsl(String title) async {
      final StringBuffer dsl = StringBuffer('#NAME "$title"\n')
        ..write('#INDEX_LANGUAGE "English"\n')
        ..write('#CONTENTS_LANGUAGE "English"\n\n');
      for (final (String key, String body) in sortedBy(stripOrder)) {
        dsl.write('$key\n\t$body\n');
      }
      final File file = File('${root.path}/$title.dsl')
        ..writeAsStringSync(dsl.toString());
      final FushiImportResult r = await FushiDicts.importDictionary(
        file.path,
        '${root.path}/out',
      );
      expect(r.success, isTrue, reason: r.error);
      return '${root.path}/out/${r.title}';
    }

    String flagOf(String dir) =>
        File('$dir/mdx_keys.flag').readAsStringSync().trim();

    List<String> phdHits(String dir) => heads(
      lookup(dir, 'Ph.D.'),
    ).where((String h) => h.startsWith('Ph.D.=>')).toList();

    test('新导入的 DSL：导入时写下 0 0，维护流程不改，Ph.D. 不按 StripKey 命中', () async {
      final String dir = await importDsl('DslKeyRulesFixture');
      expect(flagOf(dir), '0 0');
      await FushiDicts.ensureHeadwordIndexes(<String>[dir]);
      expect(flagOf(dir), '0 0');
      expect(phdHits(dir), isEmpty);
    });

    test('新导入的 Yomitan：导入时写下 0 0', () async {
      final String dir = await importYomitan('YomitanKeyRulesFixture');
      expect(flagOf(dir), '0 0');
      await FushiDicts.ensureHeadwordIndexes(<String>[dir]);
      expect(flagOf(dir), '0 0');
      expect(phdHits(dir), isEmpty);
    });

    // 带读音的 Yomitan 不建 headwords.index（不是简单词典），维护流程走不到补记；
    // 来源门控本身（直接调 ensure_mdx_key_rules）由原生测试
    // native/fushidicts/tests/mdx_key_rules_source_gate_test.cpp 钉住。这里只钉用户可见的
    // 契约：存量 Yomitan 经维护流程后不会被记成 StripKey、查词不多出 StripKey 命中。
    test('存量 Yomitan（没有 flag、键按 strip 形排）：维护后不被记成 StripKey', () async {
      final String dir = await importYomitan('LegacyYomitanKeyRulesFixture');
      final File flag = File('$dir/mdx_keys.flag')..deleteSync();
      await FushiDicts.ensureHeadwordIndexes(<String>[dir]);
      expect(
        flag.existsSync() ? flagOf(dir) : '(none)',
        isNot(startsWith('1')),
      );
      expect(phdHits(dir), isEmpty);
    });
  });

  test('MDX 没声明 StripKey：仍按原键精确匹配（行为不变）', () async {
    final String dir = await importMdx('PlainKeyFixture', '');
    final List<FushiLookupResult> phd = lookup(dir, 'Ph.D.');
    expect(
      heads(phd).where((String h) => h.startsWith('Ph.D.=>')),
      isEmpty,
      reason: heads(phd).toString(),
    );
    expect(heads(lookup(dir, 'PhD')), contains('PhD=>PhD'));
  });

  // BUG-6053 拍板 mdx-symbol-headword-c-vs-cpp：翻阅检索键 fold v2 也删 ASCII 符号（与 StripKey
  // 同一判据），StripKey 词典里只差符号的键（C / C++ / C#）按 headwords.index 定位得到彼此；
  // 纯 ASCII 符号的键（`+` / `...`）MDict 形为空，不参与 StripKey 匹配，翻阅里各自独立。
  // fold v1 时代的存量 headwords.index 由维护流程重建一次。
  group('只差 ASCII 符号的键（C / C++ / C#）', () {
    const List<(String, String)> symbolEntries = <(String, String)>[
      ('C', '<div>C-BODY</div>'),
      ('C#', '<div>CSHARP-BODY</div>'),
      ('C++', '<div>CPP-BODY</div>'),
      ('+', '<div>PLUS-BODY</div>'),
      ('...', '<div>ELLIPSIS-BODY</div>'),
      ('dog', '<div>DOG-BODY</div>'),
    ];
    const Set<String> cFamily = <String>{'C', 'C#', 'C++'};

    /// 整串匹配 [text] 的词条键。
    Set<String> whole(String dir, String text) => <String>{
      for (final FushiLookupResult r in lookup(dir, text))
        if (r.matched == text) r.term.expression,
    };

    test('StripKey 查词互查；纯符号查询只命中自己；翻阅完全一致同组', () async {
      final String dir = await importMdx(
        'SymbolFixture',
        ' Stripkey="Yes" KeyCaseSensitive="No"',
        withEntries: symbolEntries,
      );
      expect(whole(dir, 'C++'), cFamily);
      expect(whole(dir, 'C'), cFamily);
      expect(whole(dir, 'C#'), cFamily);
      expect(whole(dir, '+'), <String>{'+'});
      expect(whole(dir, '...'), <String>{'...'});

      unawaited(FushiDicts.schedule(EngineLoadSpec(termPaths: <String>[dir])));
      await FushiDicts.loadPendingAsync();
      Future<List<String>> exact(String query) async {
        final HeadwordSearchResult r = await FushiDicts.headwordSearch(
          query,
          dictionaries: <String>['SymbolFixture'],
          match: HeadwordMatch.exact,
        );
        return <String>[
          for (final HeadwordRow row in r.groups.single.rows) row.key,
        ];
      }

      // 与查询词逐字节相等的排前，其余按词典里的顺序。
      expect(await exact('C++'), <String>['C++', 'C', 'C#']);
      expect(await exact('c'), <String>['C', 'C#', 'C++']);
      expect(await exact('+'), <String>['+']);
      expect(await exact('...'), <String>['...']);
    });

    test('fold v1 时代的存量 headwords.index：维护流程只重建一次，之后互查得到', () async {
      final String dir = await importMdx(
        'LegacySymbolFixture',
        ' Stripkey="Yes" KeyCaseSensitive="No"',
        withEntries: symbolEntries,
      );
      final File index = File('$dir/headwords.index');
      final Uint8List fresh = index.readAsBytesSync();
      // 文件头 fold_version（偏移 12，u32 小端）改回 1：模拟升级前写下的索引。
      final Uint8List legacy = Uint8List.fromList(fresh);
      ByteData.sublistView(legacy).setUint32(12, 1, Endian.little);
      index.writeAsBytesSync(legacy);

      // 维护之前：旧索引不装载，按原键匹配（与升级前相同，不会变坏）。
      expect(whole(dir, 'C++'), <String>{'C++'});

      final HeadwordIndexReport first = await FushiDicts.ensureHeadwordIndexes(
        <String>[dir],
      );
      expect(first.results[dir], HeadwordIndexOutcome.built);
      final HeadwordIndexReport second = await FushiDicts.ensureHeadwordIndexes(
        <String>[dir],
      );
      expect(second.results[dir], HeadwordIndexOutcome.upToDate);
      expect(index.readAsBytesSync(), fresh);

      expect(whole(dir, 'C++'), cFamily);
    });
  });
}
