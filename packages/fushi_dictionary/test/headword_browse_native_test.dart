import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart';

/// 词典「翻阅」在真原生库上的全链路（spec `docs/specs/2026-12-10-mdx-browse-mode.md`
/// 第 2 批）：Dart 现场拼一本最小 MDX → 原生导入（写 `headwords.index` /
/// `description.html`）→ 删掉键表模拟存量词典 → 引擎装载 → 状态为 missing →
/// [FushiDicts.ensureHeadwordIndexes] 在维护 isolate 里补建 → 同一引擎直接可翻（不重载）
/// → 检索 / 窗口 / 定位 / 分段 / 付録 / 多记录 / 别名 / 隐藏前缀 / 关于 / 同通道取代。
/// 原生语义（折叠、排序、隐藏前缀的代表别名顶替等）由 ctest `headword_index_test` 钉；
/// 这一组补上 Dart 封送、引擎命令与维护命令这段。
///
/// fushidicts_ffi 动态库是硬依赖（native/crates.json：host_test_lib），缺库这一组直接
/// 失败、不 skip：加载器按 `FUSHI_DICTS_LIB` → 本仓 `native/fushidicts/prebuilt/<平台>/`
/// 的顺序找。

// ── 最小 MDX v2 容器（未加密、UTF-8、单键块、单记录块；布局同 ctest 的 mdx_fixture.hpp）──

void _be16(BytesBuilder b, int x) => b.add(<int>[(x >> 8) & 0xff, x & 0xff]);
void _be32(BytesBuilder b, int x) =>
    b.add(<int>[(x >> 24) & 0xff, (x >> 16) & 0xff, (x >> 8) & 0xff, x & 0xff]);
void _be64(BytesBuilder b, int x) {
  _be32(b, 0);
  _be32(b, x);
}

void _le32(BytesBuilder b, int x) =>
    b.add(<int>[x & 0xff, (x >> 8) & 0xff, (x >> 16) & 0xff, (x >> 24) & 0xff]);

/// comp_type（le32 = 2，zlib）+ 4 字节校验占位 + zlib(payload)。
Uint8List _zlibBlock(List<int> payload) {
  final BytesBuilder b = BytesBuilder();
  _le32(b, 2);
  _le32(b, 0);
  b.add(ZLibCodec().encode(payload));
  return b.takeBytes();
}

Uint8List buildMdx(
  String title,
  List<(String, String)> entries, {
  String extraHeaderAttrs = '',
  bool media = false, // .mdd：键是文件路径，记录不带结束符
}) {
  final BytesBuilder records = BytesBuilder();
  final List<int> offsets = <int>[];
  for (final (String _, String html) in entries) {
    offsets.add(records.length);
    records.add(utf8.encode(html));
    if (!media) records.addByte(0);
  }
  final Uint8List recordBytes = records.takeBytes();

  final BytesBuilder keys = BytesBuilder();
  for (int i = 0; i < entries.length; i++) {
    _be64(keys, offsets[i]);
    keys
      ..add(utf8.encode(entries[i].$1))
      ..addByte(0);
  }
  final Uint8List keyEntries = keys.takeBytes();
  final Uint8List keyBlock = _zlibBlock(keyEntries);

  final BytesBuilder kbi = BytesBuilder();
  _be64(kbi, entries.length);
  for (final String edge in <String>[entries.first.$1, entries.last.$1]) {
    final List<int> bytes = utf8.encode(edge);
    _be16(kbi, bytes.length);
    kbi
      ..add(bytes)
      ..addByte(0);
  }
  _be64(kbi, keyBlock.length);
  _be64(kbi, keyEntries.length);
  final Uint8List kbiPlain = kbi.takeBytes();
  final Uint8List kbiBlock = _zlibBlock(kbiPlain);

  final Uint8List recordBlock = _zlibBlock(recordBytes);

  final BytesBuilder file = BytesBuilder();
  final List<int> header = utf8.encode(
    '<Dictionary GeneratedByEngineVersion="2.0" Encrypted="0" '
    'Encoding="UTF-8" Title="$title"$extraHeaderAttrs/>',
  );
  _be32(file, header.length);
  file.add(header);
  _be32(file, 0);
  _be64(file, 1);
  _be64(file, entries.length);
  _be64(file, kbiPlain.length);
  _be64(file, kbiBlock.length);
  _be64(file, keyBlock.length);
  _be32(file, 0);
  file
    ..add(kbiBlock)
    ..add(keyBlock);
  _be64(file, 1);
  _be64(file, entries.length);
  _be64(file, 16);
  _be64(file, recordBlock.length);
  _be64(file, recordBlock.length);
  _be64(file, recordBytes.length);
  file.add(recordBlock);
  return file.takeBytes();
}

const String _title = 'BrowseFixture';

/// 头部 Description 是转义过一层的 HTML（MDict 约定）：导入时解一层写进
/// `description.html`，`&amp;amp;` 解成 `&amp;`（再往下是 HTML 自己的事）。
const String _descriptionAttr =
    ' Description="&lt;p&gt;About &amp;amp; usage&lt;/p&gt;"';
const String _descriptionHtml = '<p>About &amp; usage</p>';

const List<(String, String)> _entries = <(String, String)>[
  ('apple', '<b>apple</b> fruit'),
  ('apply', 'apply body'),
  ('banana', 'banana body'),
  ('mono', 'mono body'),
  ('MONO:1', 'internal one'),
  ('MONO:2', 'internal two'),
  ('MONO:3', 'internal three'),
  ('ねこ', '<i>猫</i> 一'),
  ('ねこ', '猫 二'),
  ('きく', '聞く本文'),
  ('聞く', '@@@LINK=きく'),
  (':about', 'about page'),
  (':app (1/2)', 'appendix one'),
  (':app (2/2)', 'appendix two'),
];

List<String> _keys(List<HeadwordRow> rows) => <String>[
  for (final HeadwordRow r in rows) r.key,
];

void main() {
  group('词典翻阅（真原生库）', () {
    late Directory root;
    late String dictDir;

    setUpAll(() async {
      await FushiDicts.preloadTransformsFrom(
        (String key) => File('../../fushi/$key').readAsString(),
      );
      root = Directory.systemTemp.createTempSync('fushi_headword_browse');
      final File mdx = File('${root.path}/$_title.mdx')
        ..writeAsBytesSync(
          buildMdx(_title, _entries, extraHeaderAttrs: _descriptionAttr),
        );
      final FushiImportResult imported = await FushiDicts.importDictionary(
        mdx.path,
        '${root.path}/out',
      );
      expect(imported.success, isTrue, reason: imported.error);
      expect(imported.title, _title);
      dictDir = '${root.path}/out/$_title';
      // 导入端写好了键表；删掉它，模拟第 1 批之前导入的存量词典。
      final File index = File('$dictDir/headwords.index');
      expect(index.existsSync(), isTrue);
      index.deleteSync();
      unawaited(
        FushiDicts.schedule(EngineLoadSpec(termPaths: <String>[dictDir])),
      );
    });

    tearDownAll(() async {
      await FushiDicts.shutdown();
      root.deleteSync(recursive: true);
    });

    test('存量词典：missing → 维护 isolate 补建 → 同一引擎直接 ready', () async {
      expect(
        await FushiDicts.headwordStates(<String>[_title, 'NoSuchDict']),
        <String, HeadwordIndexState>{
          _title: HeadwordIndexState.missing,
          'NoSuchDict': HeadwordIndexState.unsupported,
        },
      );
      // 没索引的词典检索时不出组。
      final HeadwordSearchResult before = await FushiDicts.headwordSearch(
        'a',
        dictionaries: <String>[_title],
      );
      expect(before.groups, isEmpty);

      final String gone = '${root.path}/out/Gone';
      final HeadwordIndexReport first = await FushiDicts.ensureHeadwordIndexes(
        <String>[dictDir, gone],
      );
      expect(first.results, <String, HeadwordIndexOutcome>{
        dictDir: HeadwordIndexOutcome.built,
      });
      expect(first.built, <String>[dictDir]);
      expect(first.failed, isEmpty);
      expect(first.deferred, isEmpty);
      final HeadwordIndexReport second = await FushiDicts.ensureHeadwordIndexes(
        <String>[dictDir],
      );
      expect(second.results[dictDir], HeadwordIndexOutcome.upToDate);

      expect(
        await FushiDicts.headwordStates(<String>[_title]),
        <String, HeadwordIndexState>{_title: HeadwordIndexState.ready},
      );
    });

    test('前方一致 / 完全一致检索：分组、计数、多记录与经别名命中', () async {
      final HeadwordSearchResult prefix = await FushiDicts.headwordSearch(
        'app',
        dictionaries: <String>[_title],
      );
      expect(prefix.superseded, isFalse);
      expect(prefix.groups, hasLength(1));
      final HeadwordGroup g = prefix.groups.single;
      expect(g.dictionaryName, _title);
      expect(g.total, 2);
      expect(g.totalCapped, isFalse);
      expect(_keys(g.rows), <String>['apple', 'apply']);

      final HeadwordSearchResult cat = await FushiDicts.headwordSearch(
        'ねこ',
        dictionaries: <String>[_title],
        match: HeadwordMatch.exact,
      );
      final HeadwordRow neko = cat.groups.single.rows.single;
      expect(neko.key, 'ねこ');
      expect(neko.recordCount, 2);
      expect(neko.isAlias, isFalse);

      // 「聞く」是 @@@LINK=きく：检索命中别名时给规范行，带上命中的别名。
      final HeadwordSearchResult viaAlias = await FushiDicts.headwordSearch(
        '聞く',
        dictionaries: <String>[_title],
        match: HeadwordMatch.exact,
      );
      final HeadwordRow kiku = viaAlias.groups.single.rows.single;
      expect(kiku.key, 'きく');
      expect(kiku.viaAlias, '聞く');

      final HeadwordSearchResult suffix = await FushiDicts.headwordSearch(
        'le',
        dictionaries: <String>[_title],
        match: HeadwordMatch.suffix,
      );
      expect(suffix.groups.single.rows.map((HeadwordRow r) => r.key), <String>[
        'apple',
      ]);
      final HeadwordSearchResult wildcard = await FushiDicts.headwordSearch(
        'a?p*e',
        dictionaries: <String>[_title],
        match: HeadwordMatch.pattern,
      );
      expect(wildcard.groups.single.rows.single.key, 'apple');
    });

    test('窗口 / 定位 / 分段 / 释义 / 付録 / 关于', () async {
      final int? apple = await FushiDicts.headwordLocate(_title, 'apple');
      expect(apple, 0);
      final List<HeadwordRow> window = await FushiDicts.headwordWindow(
        _title,
        apple!,
        after: 2,
      );
      expect(_keys(window), <String>['apple', 'apply', 'banana']);
      expect(<int>[for (final HeadwordRow r in window) r.rank], <int>[0, 1, 2]);

      // 别名定位到规范行。
      final int? kiku = await FushiDicts.headwordLocate(_title, 'きく');
      expect(await FushiDicts.headwordLocate(_title, '聞く'), kiku);
      expect(await FushiDicts.headwordLocate(_title, 'zzz'), isNull);

      final List<HeadwordSection> sections = await FushiDicts.headwordSections(
        _title,
      );
      final Map<String, int> counts = <String, int>{
        for (final HeadwordSection s in sections) s.bucket: s.count,
      };
      expect(counts['a'], 2);
      expect(counts['b'], 1);
      expect(counts['m'], 4); // mono + MONO:1..3

      expect(await FushiDicts.headwordRecords(_title, 'ねこ'), <String>[
        '<i>猫</i> 一',
        '猫 二',
      ]);
      expect(await FushiDicts.headwordRecords(_title, '聞く'), <String>['聞く本文']);
      expect(await FushiDicts.headwordRecords(_title, 'nothing'), isEmpty);

      final List<SpecialKeyGroup> special =
          await FushiDicts.headwordSpecialKeys(_title);
      expect(
        <String>[for (final SpecialKeyGroup s in special) s.name],
        <String>['about', 'app'],
      );
      final SpecialKeyGroup app = special[1];
      expect(
        <int>[for (final SpecialKeyPage p in app.pages) p.page],
        <int>[1, 2],
      );
      expect(app.pages.first.key, ':app (1/2)');
      expect(app.pages.first.pageCount, 2);

      expect(await FushiDicts.headwordDescription(_title), _descriptionHtml);
      expect(await FushiDicts.headwordDescription('NoSuchDict'), isNull);
    });

    test('隐藏前缀：检索 / 窗口 / 分段排除，按键取释义不受影响', () async {
      const List<String> hide = <String>['MONO:'];
      final HeadwordSearchResult open = await FushiDicts.headwordSearch(
        'mono',
        dictionaries: <String>[_title],
      );
      expect(open.groups.single.total, 4);
      final HeadwordSearchResult hidden = await FushiDicts.headwordSearch(
        'mono',
        dictionaries: <String>[_title],
        hiddenKeyPrefixes: <String, List<String>>{_title: hide},
      );
      expect(hidden.groups.single.total, 1);
      expect(_keys(hidden.groups.single.rows), <String>['mono']);

      final List<HeadwordSection> sections = await FushiDicts.headwordSections(
        _title,
        hiddenKeyPrefixes: hide,
      );
      expect(
        <String, int>{
          for (final HeadwordSection s in sections) s.bucket: s.count,
        }['m'],
        1,
      );

      final int? mono = await FushiDicts.headwordLocate(
        _title,
        'mono',
        hiddenKeyPrefixes: hide,
      );
      final List<HeadwordRow> around = await FushiDicts.headwordWindow(
        _title,
        mono!,
        before: 10,
        after: 10,
        hiddenKeyPrefixes: hide,
      );
      expect(_keys(around).where((String k) => k.startsWith('MONO:')), isEmpty);
      expect(_keys(around), contains('mono'));

      // 前缀区分大小写：`mono:` 不藏 `MONO:*`。
      final HeadwordSearchResult caseSensitive =
          await FushiDicts.headwordSearch(
            'mono',
            dictionaries: <String>[_title],
            hiddenKeyPrefixes: <String, List<String>>{
              _title: <String>['mono:'],
            },
          );
      expect(caseSensitive.groups.single.total, 4);

      // 被隐藏的键照样能按键取释义（查词 / entry:// / dictionary.article.get）。
      expect(await FushiDicts.headwordRecords(_title, 'MONO:2'), <String>[
        'internal two',
      ]);
    });

    test('同通道新检索取代旧检索；取消票据单调递增', () async {
      final int t1 = FushiDicts.headwordCancel(HeadwordSearchChannel.browse);
      final int t2 = FushiDicts.headwordCancel(HeadwordSearchChannel.browse);
      expect(t2, greaterThan(t1));
      // 先发的一次在引擎里还没跑，第二次发出前就把它作废了。「还没跑」要由测试
      // 造出来：引擎是另一个线程上的 isolate，先发的命令一发出就可能被它立刻跑完
      // （小词典几微秒），赶在本 isolate 执行第二次的作废之前——那时它拿到的是完整
      // 结果、superseded 为 false，这是正确行为（BUG-6217）。这里登记一份未落定的
      // spec 派生：内容命令先等派生、再发给引擎，票据却在调用时同步领取，于是两次
      // 检索都在引擎之外排着，第二次的作废必然先于第一次开跑。
      final Completer<void> gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      FushiDicts.noteSpecDerivation(gate.future);
      final Future<HeadwordSearchResult> stale = FushiDicts.headwordSearch(
        'a',
        dictionaries: <String>[_title],
        channel: HeadwordSearchChannel.browse,
      );
      final Future<HeadwordSearchResult> fresh = FushiDicts.headwordSearch(
        'a',
        dictionaries: <String>[_title],
        channel: HeadwordSearchChannel.browse,
      );
      gate.complete();
      expect((await stale).superseded, isTrue);
      final HeadwordSearchResult latest = await fresh;
      expect(latest.superseded, isFalse);
      expect(_keys(latest.groups.single.rows), <String>['apple', 'apply']);
      // 别的通道不受影响。
      final HeadwordSearchResult other = await FushiDicts.headwordSearch(
        'b',
        dictionaries: <String>[_title],
        channel: HeadwordSearchChannel.lookupBridge,
      );
      expect(other.superseded, isFalse);
      expect(_keys(other.groups.single.rows), <String>['banana']);
    });

    test('词典自带的检索分栏与竖排声明：行带命中文字、所属词头与锚点', () async {
      const Map<String, String> assets = <String, String>{
        'manifest':
            '{"version":1,"rowSize":2,"tabs":[["Example",["starts"],'
            '[["a","ん","terms-0-0"]],false]]}',
        'terms-0-0': '[["ご飯",[0]]]',
        'rows-0': '[["きく","ex1","ご飯を食べる","",""]]',
      };
      final Directory src = Directory('${root.path}/scoped')..createSync();
      File('${src.path}/Scoped.mdd').writeAsBytesSync(
        buildMdx('Scoped', <(String, String)>[
          for (final MapEntry<String, String> f in assets.entries)
            (
              '\\monokakido-search\\${f.key}.js',
              'monokakidoSearch.put(${f.value});',
            ),
        ], media: true),
      );
      File(
        '${src.path}/settings.ini',
      ).writeAsStringSync('[Writing]\ndirection = vertical\n');
      final File file = File('${src.path}/Scoped.mdx')
        ..writeAsBytesSync(
          buildMdx('Scoped', <(String, String)>[('きく', '<b>kiku</b>')]),
        );
      final FushiImportResult imported = await FushiDicts.importDictionary(
        file.path,
        '${root.path}/out',
      );
      expect(imported.success, isTrue, reason: imported.error);
      unawaited(
        FushiDicts.schedule(
          EngineLoadSpec(
            termPaths: <String>[dictDir, '${root.path}/out/Scoped'],
          ),
        ),
      );
      final List<String> both = <String>[_title, 'Scoped'];
      expect(await FushiDicts.headwordTraits(both), <String, HeadwordTraits>{
        _title: HeadwordTraits.none,
        'Scoped': const HeadwordTraits(
          scopes: <HeadwordScope>{
            HeadwordScope.headword,
            HeadwordScope.example,
          },
          vertical: true,
        ),
      });
      final HeadwordSearchResult hits = await FushiDicts.headwordSearch(
        'ご飯',
        dictionaries: both,
        scope: HeadwordScope.example,
      );
      final HeadwordRow row = hits.groups.single.rows.single;
      expect(hits.groups.single.dictionaryName, 'Scoped');
      expect(row.key, 'きく');
      expect((row.text, row.anchor), ('ご飯を食べる', 'ex1'));
      final HeadwordSearchResult words = await FushiDicts.headwordSearch(
        'きく',
        dictionaries: <String>['Scoped'],
      );
      expect(words.groups.single.rows.single.text, isNull);
    });

    test('存量词典补标竖排（declareVertical）：装载后读得到，重复标不再写', () async {
      final Directory src = Directory('${root.path}/plain')..createSync();
      final File file = File('${src.path}/Plain.mdx')
        ..writeAsBytesSync(
          buildMdx('Plain', <(String, String)>[('きく', '<b>kiku</b>')]),
        );
      final FushiImportResult imported = await FushiDicts.importDictionary(
        file.path,
        '${root.path}/out',
      );
      expect(imported.success, isTrue, reason: imported.error);
      final String dir = '${root.path}/out/Plain';
      expect(File('$dir/$kVerticalTextFlagFile').existsSync(), isFalse);
      expect(await FushiDicts.declareVertical(dir), isTrue);
      expect(await FushiDicts.declareVertical(dir), isFalse);
      expect(
        await FushiDicts.declareVertical('${root.path}/out/NoSuchDict'),
        isFalse,
      );
      expect(Directory('${root.path}/out/NoSuchDict').existsSync(), isFalse);
      unawaited(
        FushiDicts.schedule(EngineLoadSpec(termPaths: <String>[dictDir, dir])),
      );
      expect(
        await FushiDicts.headwordTraits(<String>[_title, 'Plain']),
        <String, HeadwordTraits>{
          _title: HeadwordTraits.none,
          'Plain': const HeadwordTraits(vertical: true),
        },
      );
    });

    test('Yomitan 词典不能翻阅：不建键表、报 unsupported、检索不出组', () async {
      final Archive zip = Archive();
      for (final MapEntry<String, Object?> f in <String, Object?>{
        'index.json': <String, Object?>{
          'title': 'YomiEn',
          'format': 3,
          'revision': '1',
        },
        'term_bank_1.json': <Object?>[
          <Object?>[
            'apple',
            '',
            '',
            'n',
            0,
            <String>['a fruit'],
            1,
            '',
          ],
        ],
      }.entries) {
        final List<int> bytes = utf8.encode(jsonEncode(f.value));
        zip.addFile(ArchiveFile(f.key, bytes.length, bytes));
      }
      final File file = File('${root.path}/yomi.zip')
        ..writeAsBytesSync(ZipEncoder().encode(zip)!);
      final FushiImportResult imported = await FushiDicts.importDictionary(
        file.path,
        '${root.path}/out',
      );
      expect(imported.success, isTrue, reason: imported.error);
      final String dir = '${root.path}/out/YomiEn';
      expect(
        (await FushiDicts.ensureHeadwordIndexes(<String>[dir])).results[dir],
        HeadwordIndexOutcome.unsupported,
      );
      unawaited(
        FushiDicts.schedule(EngineLoadSpec(termPaths: <String>[dictDir, dir])),
      );
      expect(
        await FushiDicts.headwordStates(<String>[_title, 'YomiEn']),
        <String, HeadwordIndexState>{
          _title: HeadwordIndexState.ready,
          'YomiEn': HeadwordIndexState.unsupported,
        },
      );
      final HeadwordSearchResult hits = await FushiDicts.headwordSearch(
        'apple',
        dictionaries: <String>[_title, 'YomiEn'],
      );
      expect(hits.groups.single.dictionaryName, _title);
    });

    test('有词典在导入 / 删除时，维护报 deferred，结束后 whenMappingsUsable 完成', () async {
      bool usable = false;
      late Future<void> waiting;
      await FushiDicts.withMappingsReleased(() async {
        waiting = FushiDicts.whenMappingsUsable().then((_) => usable = true);
        expect(
          (await FushiDicts.ensureHeadwordIndexes(<String>[dictDir])).deferred,
          <String>[dictDir],
        );
        expect(usable, isFalse);
      });
      await waiting;
      expect(
        (await FushiDicts.ensureHeadwordIndexes(<String>[dictDir])).deferred,
        isEmpty,
      );
    });
  });
}
