import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

  // 本功能之前导入的 MDX 没有 mdx_keys.flag，源 .mdx 也不保留（路径没记）。维护流程
  // （FushiDicts.ensureHeadwordIndexes → 原生 ensure_mdx_key_rules）从记录顺序推断：MDX 键块
  // 按头部规则排序，StripKey 词典按「删 ASCII 非字母数字 + 转小写」的形排。
  group('存量 MDX（导入时没留 mdx_keys.flag）经维护流程补记', () {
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
        (String a, String b) {
          final int c = byBytes(stripForm(a), stripForm(b));
          return c != 0 ? c : byBytes(a, b);
        },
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
}
