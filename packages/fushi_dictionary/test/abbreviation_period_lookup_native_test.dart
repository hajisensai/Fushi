import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/engine_testing.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

/// 查「Ph.D.」整条查不到（ジーニアス英和 第6版 的 Yomitan 包里明明有词头 `Ph.D.`）：
/// 查询串进引擎前 [normalizeLookupTerm] 把句尾的 `.` 当句号剥掉，引擎拿到的是
/// `Ph.D`，候选前缀 Ph.D / Ph. / Ph 里没有 `Ph.D.`。U.S. / e.g. / a.m. 以及只有一段的
/// Calif. / Col. 这类把句点收进词头的缩写整类同病。
///
/// 现在同 Yomitan：句尾那一个点留给引擎，候选由长到短，`Calif.` 命中词头 `Calif.`、
/// `dog.` 落到 `dog`；结果里给人看 / 记历史的查询词只在点被匹配用上时才带点。
///
/// 这里走真管线：[prepareLookupText]（app 与服务端共用的唯一入口）清洗后交给真原生
/// 引擎。fushidicts_ffi 动态库是硬依赖（与其余 *_native_test 同一套加载规则），缺库
/// 直接失败、不 skip。
void main() {
  late Directory root;
  late String dictDir;

  setUpAll(() async {
    await FushiDicts.preloadTransformsFrom(
      (String key) => File('../../fushi/$key').readAsString(),
    );
    root = Directory.systemTemp.createTempSync('fushi_abbrev_period');
    final Archive archive = Archive();
    void add(String name, String content) {
      final List<int> bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    }

    List<Object> term(String expression) => <Object>[
      expression,
      '',
      '',
      '',
      0,
      <String>['gloss of $expression'],
      0,
      '',
    ];
    add('index.json', '{"title":"AbbrevPeriod","format":3,"revision":"1"}');
    add(
      'term_bank_1.json',
      jsonEncode(<Object>[
        term('Ph.D.'),
        term('U.S.'),
        term('e.g.'),
        term('a.m.'),
        term('Calif.'),
        term('dog'),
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

  List<String> lookup(String raw) {
    final PreparedLookupText text = prepareLookupText(raw);
    return <String>[
      for (final FushiLookupResult r in EngineUnderTest.instance.lookup(
        text.term,
        scanLength: 16,
      ))
        r.term.expression,
    ];
  }

  test('abbreviation period: 句尾带点的缩写词头经清洗后仍能查到', () {
    EngineUnderTest.load(termPaths: <String>[dictDir]);
    // 搜索框里直接输入（整串以缩写收尾）。
    expect(lookup('Ph.D.'), contains('Ph.D.'));
    expect(lookup('U.S.'), contains('U.S.'));
    expect(lookup('e.g.'), contains('e.g.'));
    expect(lookup('a.m.'), contains('a.m.'));
    // 外面还包着引号 / 括号 / 逗号（剪贴板、字幕取到句末）。
    expect(lookup('(Ph.D.)'), contains('Ph.D.'));
    expect(lookup('“e.g.,”'), contains('e.g.'));
    // 取词串在缩写之后还带着后文：句中的点本来就不剥，照常命中。
    expect(lookup('Ph.D. in physics'), contains('Ph.D.'));
    // 只有一段的缩写：词典只收带点写法。
    expect(lookup('Calif.'), contains('Calif.'));
    // 普通句号收尾的词不受影响：dog. 仍命中 dog。
    expect(lookup('dog.'), contains('dog'));
  });

  test('abbreviation period: 结果的查询词只在句点被匹配用上时带点（历史 / 显示）', () async {
    unawaited(
      FushiDicts.schedule(EngineLoadSpec(termPaths: <String>[dictDir])),
    );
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
    expect(await searchTermOf('Calif.'), 'Calif.');
    expect(await searchTermOf('Ph.D.'), 'Ph.D.');
    expect(await searchTermOf('dog'), 'dog');
  });
}
