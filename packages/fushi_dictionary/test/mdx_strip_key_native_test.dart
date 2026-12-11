import 'dart:async';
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

  Future<String> importMdx(String title, String headerAttrs) async {
    final File mdx = File('${root.path}/$title.mdx')
      ..writeAsBytesSync(
        buildMdx(title, entries, extraHeaderAttrs: headerAttrs),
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
