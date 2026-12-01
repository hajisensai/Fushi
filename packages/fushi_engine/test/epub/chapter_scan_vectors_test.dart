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
    const Map<int, (String, String)> fuzzDigests = <int, (String, String)>{
      1: (
        '2d0086c227e05b7933ee06d9b32d5667db56c7ea3acc82c344f065c6300a2379',
        '965037bec9872dd884e8f78f1fe177880be776c403c55781855c7656ed0d2a35',
      ),
      2: (
        '54641c2af92e762acf5289366c638f5fbff3dc48b2be96569cb301c526607cea',
        'e7521be9e0b3253f55b9079eaf73a1a6fc1a435e0bcf0183fcfb8bd1ac0a4812',
      ),
      3: (
        '8409d009bd652da156126c404c899559b91f77cbe6c4e19d15f31d336dc21319',
        '6e888e4397adbc6038e95c479617972159539d3ede455fb673f8a22c0091e166',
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

  test('chapters the old parser threw on still throw; images skips them', () {
    // package:html 的数字字符引用走 int.parse，超出 64 位就抛 FormatException。
    const List<String> throwing = <String>[
      '<p>&#99999999999999999999;</p>',
      '<p>&#x8000000000000000;</p>',
      '<p title="&#99999999999999999999;">x</p>',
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
      expect(() => book.chapterPlainText(i), throwsFormatException);
      expect(() => book.chapterCharacterCount(i), throwsFormatException);
      expect(() => book.chapterSearchText(i), throwsFormatException);
    }
    expect(book.chapterPlainText(3), '本文');
    expect(
      <String>[for (final EpubImageRef r in book.images) r.src],
      <String>['OEBPS/a.jpg'],
    );
  });
}
