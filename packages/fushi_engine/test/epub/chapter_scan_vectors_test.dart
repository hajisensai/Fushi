// EPUB 章节 DOM 派生量（纯文本 / 读音轨 / 学习字数 / 锚点偏移 / 纯图片章 / 图片引用 /
// 插图索引 / 全书搜索文本）的回归：期望值全部由删除前的 Dart 实现（`package:html`
// 0.15.6 建树 + Dart 遍历）生成，现实现（`ffc_parse_epub_chapter`，Rust 里的
// `package:html` 逐行移植）必须逐字相同——学习统计、阅读位置、有声书 cue 偏移都建在
// 这些数上。生成方式见 chapter_scan_vectors/chapter_scan_vectors.dart。
import 'dart:io';

import 'package:fushi_engine/epub/epub_book.dart';
import 'package:test/test.dart';

import 'chapter_scan_vectors/chapter_scan_vectors.dart';

String _fixture(String name) {
  final List<String> candidates = <String>[
    'test/epub/chapter_scan_vectors/$name',
    'packages/fushi_engine/test/epub/chapter_scan_vectors/$name',
  ];
  for (final String path in candidates) {
    final File f = File(path);
    if (f.existsSync()) return f.readAsStringSync();
  }
  throw StateError('fixture $name not found from ${Directory.current.path}');
}

void main() {
  group('chapter scan vectors (old package:html implementation)', () {
    final List<String> edgeCases = splitCorpus(_fixture('edge_cases.html.txt'));

    test('hand-written edge cases: full dump', () {
      expect(edgeCases, hasLength(234));
      expect(
        chapterScanVectorDump(edgeCases),
        _fixture('edge_cases.scan.expected.txt'),
      );
    });

    test('hand-written edge cases: search text', () {
      expect(
        chapterSearchVectorDump(edgeCases),
        _fixture('edge_cases.search.expected.txt'),
      );
    });

    // 3 个种子 × 3000 章的标签汤 + 真书常见片段；只入库整份转储的 SHA-256。
    //
    // 扫描转储的摘要在「章内图片引用按文件去重」时有意重算过一次：新旧转储逐行比对
    // （20107 行），只有 427 行的 `refs=` 栏变化，且全是删掉同一文件的重复引用
    // （`<img>` + SVG `<image>` 指同一张图、KCC Panel View 的隐藏放大区），其余
    // 字段逐字未变。搜索转储不含 `refs=`，摘要不动。
    //
    // 搜索转储的摘要在「ruby 注释判据收成一个」（G4 复审，Rust `is_ruby_annotation` /
    // JS `isFurigana`）时有意重算过一次：搜索文本原先只跳 `rt` / `rp`、留着 `rtc` 直接带的
    // 文字，与章节纯文本（有声书匹配器、学习字数）口径不一；现在 `rtc` 子树同样跳过。手写
    // 边界用例只有 ch59（带 `<rtc>` 文字）一行变化（5 → 4 码元）；扫描转储摘要逐字未变。
    //
    // 两份转储（连同手写边界用例的两份期望文件）在「从不渲染的元素不算正文」（G4 第 3 轮
    // 复审，Rust `is_non_body_text` / JS `isNonBodyText`，BUG-5742）时有意重算过一次：
    // `script` / `style` / `noscript` / `template` / `title` / `noembed` / `noframes` /
    // `datalist` 的文字原先算进纯文本、字数、锚点、插图位置与搜索文本，现在与 VN、浏览器
    // 渲染一致地跳过。手写边界用例扫描转储 18 行、搜索转储 16 行变化，全是含这类元素的章：
    // 纯文本 / 字数变少、其后的锚点与插图位置前移、只剩样式 + 插图的章变成纯图片章；不含
    // 这类元素的章逐字未变。
    const Map<int, (String, String)> fuzzDigests = <int, (String, String)>{
      1: (
        '1b13f6fc3a10f116754a79e20daca68306534326580ac85802d57c40a70d9618',
        'f4c85acf0c00f3ac2c4f029e19e2ac79ee10c133c06dde6e4cd6bc294c501801',
      ),
      2: (
        '2ebdc509128533e2e8a2d3f08d4c7ad74e4bd1987e8da8955643687471c4e69c',
        'b21308fb29801767d6e76528430ebd0a7975e22475822137b1a81f8e0fcf7002',
      ),
      3: (
        'ee16c30edc66c50f5488cde11c4fdaf100874a84329b4543abedc64f36694720',
        'f27d651ea37e2e0800a7bf156c11e20186b3bdb327d03b83d5b07782493f669e',
      ),
    };
    for (final MapEntry<int, (String, String)> e in fuzzDigests.entries) {
      test('fixed-seed corpus ${e.key}', () {
        final List<String> docs = chapterScanFuzzCorpus(e.key, 3000);
        expect(vectorDigest(chapterScanVectorDump(docs)), e.value.$1);
        expect(vectorDigest(chapterSearchVectorDump(docs)), e.value.$2);
      });
    }
  });

  test('解析不了的一章按空章算，不让整本书的导入 / 搜索 / 插图列表失败', () {
    // 扫描器对超出 64 位的数字字符引用、超过解析上限的标签都报失败。
    final StringBuffer hostile = StringBuffer('<body><p>');
    for (int i = 0; i < 40; i++) {
      hostile.write("<font color='${'x' * 2000}$i'>");
    }
    hostile.write('</p>${'<p>a</p>' * 20000}');
    final List<String> throwing = <String>[
      '<p>&#99999999999999999999;</p>',
      '<p>&#x8000000000000000;</p>',
      '<p title="&#99999999999999999999;">x</p>',
      hostile.toString(),
    ];
    final EpubBook book = EpubBook(
      title: 't',
      chapters: <EpubChapter>[
        for (int i = 0; i < throwing.length; i++)
          EpubChapter(
            id: 'c$i',
            href: 'OEBPS/c$i.xhtml',
            mediaType: 'application/xhtml+xml',
            html: throwing[i],
          ),
        EpubChapter(
          id: 'ok',
          href: 'OEBPS/ok.xhtml',
          mediaType: 'application/xhtml+xml',
          html: '<body><p>本文<img src="a.jpg"/></p></body>',
        ),
      ],
    );
    for (int i = 0; i < throwing.length; i++) {
      expect(book.chapterPlainText(i), '');
      expect(book.chapterCharacterCount(i), 0);
      expect(book.chapterSearchText(i), '');
    }
    expect(book.chapterPlainText(throwing.length), '本文');
    expect(
      <String>[for (final EpubImageRef r in book.images) r.src],
      <String>['OEBPS/a.jpg'],
    );
  });
}
