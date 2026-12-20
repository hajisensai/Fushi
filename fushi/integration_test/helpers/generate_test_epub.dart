/// Generates a synthetic test EPUB with marker paragraphs for pagination testing.
///
/// Run: dart run integration_test/helpers/generate_test_epub.dart
/// Output: integration_test/fixtures/test_pagination.epub
///
/// Also imported by reader_pagination_test.dart (EpubGenerator) to seed the
/// marker book at runtime, so the suite is hermetic on a fresh install.
// ignore_for_file: avoid_print
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_audio/fushi_audio_core.dart'
    show EpubBuilder, EpubManifestItem, EpubPackage, EpubTocEntry;

import 'generate_test_image.dart';

void main() {
  final epub = EpubGenerator();
  final bytes = epub.generate();
  final outFile = File('integration_test/fixtures/test_pagination.epub');
  outFile.createSync(recursive: true);
  outFile.writeAsBytesSync(bytes);
  print('Generated ${outFile.path} (${bytes.length} bytes)');
}

class EpubGenerator {
  /// [withRealImages] = true 时额外生成两章带**真实体量**插图的章节（1600×2400 PNG，
  /// 见 [TestImageGenerator]）：一章纯整页插图（走 eager 路径），一章图文混排（走
  /// lazy 路径）。默认 false —— 既有测试的书一字不变。
  const EpubGenerator({this.withRealImages = false});

  final bool withRealImages;

  static const int standardChapterMarkerCount = 420;

  /// 真实插图章的文件名（spine 顺序在最后两章）。
  static const List<String> realImageChapters = <String>[
    'chapter_09_photo_only',
    'chapter_10_photo_text',
  ];

  static const List<String> realImageTitles = <String>[
    '第九章　実寸挿絵のみ',
    '第十章　実寸挿絵と本文',
  ];

  /// 纯插图章的图片张数 / 图文混排章的图片张数。
  static const int photoOnlyCount = 3;
  static const int photoTextCount = 4;

  static const _lookupLead = 'testword 猫 testword 猫 testword 猫。';

  static const _jpTexts = [
    '桜の花が咲き始めた頃、少年は初めてその図書館を訪れた。古い木の扉を押し開けると、埃の匂いと紙の香りが混ざり合った空気が流れ出てきた。',
    '窓から差し込む午後の光が、本棚の間を縫うように伸びていた。少年は息を殺して、その光の道を辿った。',
    '図書館の奥には、誰も近寄らない古びた書架があった。そこには、背表紙の文字も読めないほど古い本が並んでいた。',
    '少年が一冊の本を手に取ると、ページの間から小さな鍵が落ちた。銀色に光るその鍵は、どこかの扉を開けるもののようだった。',
    '彼は鍵を握りしめ、図書館の中を探索し始めた。廊下の突き当たりに、見覚えのない扉を見つけた。',
    '扉の向こうには、想像もしなかった世界が広がっていた。空は紫色で、二つの月が浮かんでいた。',
    '風が吹くたびに、木々の葉が音楽を奏でた。まるで森全体が一つの楽器のようだった。',
    '小さな川のほとりに座って、少年は持ってきた本を開いた。物語の中の世界と、今いる世界が重なって見えた。',
    '日が暮れ始めると、森の中に小さな灯りが点り始めた。蛍のような光が、道を示すように飛んでいた。',
    '少年は光に導かれるまま歩き続けた。やがて、大きな湖にたどり着いた。湖面に映る二つの月が、静かに揺れていた。',
  ];

  static const _shortTexts = ['朝の光。', '風が吹く。', '鳥が鳴いた。', '花が咲いた。', '雨が止んだ。'];

  static const _longText =
      '彼女は長い間、窓の外を見つめていた。街を歩く人々、走り去る車、風に揺れる街路樹。'
      'すべてが日常の一部であり、特別なことは何もなかった。しかし、今日は何かが違った。'
      '空気の匂いが変わったのか、光の色が変わったのか、それとも自分自身が変わったのか。'
      '彼女にはわからなかった。ただ、胸の奥で何かが動いたような気がした。'
      'それは期待かもしれないし、不安かもしれない。あるいは、その両方が混ざり合ったものかもしれない。';

  Uint8List generate() {
    // (file stem, title, body). The stem is both the manifest id and the file
    // name (`<stem>.xhtml`), and the spine / TOC follow this order.
    final List<({String stem, String title, String body})> chapters =
        <({String stem, String title, String body})>[
          (
            stem: 'chapter_01_standard',
            title: '第一章　標準テスト',
            // Standard Japanese paragraphs (420 markers)
            body: _generateStandard(standardChapterMarkerCount),
          ),
          (
            stem: 'chapter_02_short',
            title: '第二章　短章テスト',
            // Very short (5 markers, tests 1-2 page scenarios)
            body: _generateShort(5),
          ),
          (
            stem: 'chapter_03_images',
            title: '第三章　画像混在テスト',
            // Mixed images + text (50 markers + inline SVG)
            body: _generateWithImages(50),
          ),
          (
            stem: 'chapter_04_ruby',
            title: '第四章　振り仮名テスト',
            // Heavy ruby/furigana (100 markers)
            body: _generateWithRuby(100),
          ),
          (
            stem: 'chapter_05_vertical',
            title: '第五章　縦書きテスト',
            // Vertical-optimized (100 markers with vertical-friendly content)
            body: _generateStandard(100),
          ),
          (
            stem: 'chapter_06_mixed',
            title: '第六章　混合要素テスト',
            // Mixed elements - headings, lists, blockquotes (80 markers)
            body: _generateMixed(80),
          ),
          (
            stem: 'chapter_07_long',
            title: '第七章　長文テスト',
            // Long chapter (500 markers)
            body: _generateStandard(500),
          ),
          (
            stem: 'chapter_08_monoruby',
            title: '第八章　連番振り仮名テスト',
            // JIS mono-ruby (rb/rtc group ruby, 120 markers). Mirrors the
            // user's TODO-1308 book form (<ruby><rb>貫</rb><rb>禄</rb><rtc>
            // <rt>かん</rt><rt>ろく</rt></rtc></ruby>) so favorite/jump landing
            // can be measured on the exact DOM shape where base chars live in
            // <rb> and furigana in <rtc><rt>.
            body: _generateWithMonoRuby(120),
          ),
        ];
    final List<EpubManifestItem> images = <EpubManifestItem>[];

    if (withRealImages) {
      const TestImageGenerator gen = TestImageGenerator();
      int seed = 1;
      final StringBuffer photoOnly = StringBuffer();
      for (int i = 1; i <= photoOnlyCount; i++) {
        images.add(_png('photo_$i', gen.pngBytes(seed: seed++)));
        photoOnly.writeln(
          '  <div class="illust"><img src="images/photo_$i.png" '
          'alt="挿絵$i"/></div>',
        );
      }
      chapters.add((
        stem: realImageChapters[0],
        title: realImageTitles[0],
        body: photoOnly.toString(),
      ));

      final StringBuffer photoText = StringBuffer();
      for (int i = 1; i <= photoTextCount; i++) {
        images.add(_png('inline_$i', gen.pngBytes(seed: seed++)));
        photoText.writeln(
          '  <div class="illust"><img src="images/inline_$i.png" '
          'alt="挿絵$i"/></div>',
        );
        photoText.write(_generateStandard(25));
      }
      chapters.add((
        stem: realImageChapters[1],
        title: realImageTitles[1],
        body: photoText.toString(),
      ));
    }

    return EpubBuilder.assemblePackage(
      EpubPackage(
        identifier: 'urn:uuid:test-pagination-epub-001',
        title: 'Pagination Test Book',
        languageTag: 'ja',
        author: 'Fushi Test Suite',
        modified: DateTime.utc(2026),
        manifest: <EpubManifestItem>[
          EpubManifestItem(
            id: 'css',
            href: 'stylesheet.css',
            mediaType: 'text/css',
            bytes: _utf8(_stylesheet),
          ),
          for (final c in chapters)
            EpubManifestItem.xhtml(
              id: c.stem,
              href: '${c.stem}.xhtml',
              xhtml: _buildChapter(c.title, c.body),
            ),
          ...images,
        ],
        spine: <String>[for (final c in chapters) c.stem],
        toc: <EpubTocEntry>[
          for (final c in chapters)
            EpubTocEntry(title: c.title, href: '${c.stem}.xhtml'),
        ],
      ),
    );
  }

  EpubManifestItem _png(String id, Uint8List bytes) => EpubManifestItem(
    id: id,
    href: 'images/$id.png',
    mediaType: 'image/png',
    bytes: bytes,
  );

  String _generateStandard(int count) {
    final buf = StringBuffer();
    for (int i = 1; i <= count; i++) {
      final id = i.toString().padLeft(3, '0');
      final text = _jpTexts[(i - 1) % _jpTexts.length];
      buf.writeln('  <p id="m$id">【M$id】$_lookupLead$text</p>');
    }
    return buf.toString();
  }

  String _generateShort(int count) {
    final buf = StringBuffer();
    for (int i = 1; i <= count; i++) {
      final id = i.toString().padLeft(3, '0');
      final text = _shortTexts[(i - 1) % _shortTexts.length];
      buf.writeln('  <p id="m$id">【M$id】$text</p>');
    }
    return buf.toString();
  }

  String _generateWithImages(int count) {
    final buf = StringBuffer();
    for (int i = 1; i <= count; i++) {
      final id = i.toString().padLeft(3, '0');
      final text = _jpTexts[(i - 1) % _jpTexts.length];
      buf.writeln('  <p id="m$id">【M$id】$text</p>');
      if (i % 5 == 0) {
        buf.writeln(
          '  <svg xmlns="http://www.w3.org/2000/svg" width="200" height="150" '
          'viewBox="0 0 200 150">'
          '<rect width="200" height="150" fill="#ddd"/>'
          '<text x="100" y="75" text-anchor="middle" '
          'font-size="14" fill="#666">Image $i</text></svg>',
        );
      }
    }
    return buf.toString();
  }

  String _generateWithRuby(int count) {
    final rubyPairs = [
      ['図書館', 'としょかん'],
      ['少年', 'しょうねん'],
      ['世界', 'せかい'],
      ['物語', 'ものがたり'],
      ['音楽', 'おんがく'],
      ['記憶', 'きおく'],
      ['冒険', 'ぼうけん'],
      ['秘密', 'ひみつ'],
      ['未来', 'みらい'],
      ['約束', 'やくそく'],
    ];
    final buf = StringBuffer();
    for (int i = 1; i <= count; i++) {
      final id = i.toString().padLeft(3, '0');
      final pair = rubyPairs[(i - 1) % rubyPairs.length];
      buf.writeln(
        '  <p id="m$id">【M$id】'
        '<ruby>${pair[0]}<rt>${pair[1]}</rt></ruby>'
        'の中で、彼は新しい'
        '<ruby>${rubyPairs[(i + 2) % rubyPairs.length][0]}'
        '<rt>${rubyPairs[(i + 2) % rubyPairs.length][1]}</rt></ruby>'
        'を見つけた。それは彼の人生を変える出来事だった。</p>',
      );
    }
    return buf.toString();
  }

  /// JIS mono-ruby / group ruby: base chars in adjacent <rb>, furigana in a
  /// trailing <rtc><rt>. Matches the user's TODO-1308 book DOM so a favorite/
  /// jump can be measured where the target char is a text node inside <rb>.
  String _generateWithMonoRuby(int count) {
    const monoPairs = <List<String>>[
      ['貫禄', 'かんろく'],
      ['颯爽', 'さっそう'],
      ['憂鬱', 'ゆううつ'],
      ['薔薇', 'ばら'],
      ['麒麟', 'きりん'],
      ['葛藤', 'かっとう'],
      ['桔梗', 'ききょう'],
      ['林檎', 'りんご'],
    ];
    final buf = StringBuffer();
    for (int i = 1; i <= count; i++) {
      final id = i.toString().padLeft(3, '0');
      final pair = monoPairs[(i - 1) % monoPairs.length];
      final bases = pair[0].split('');
      final readings = _splitReadingForBases(pair[1], bases.length);
      final rb = bases.map((b) => '<rb>$b</rb>').join();
      final rt = readings.map((r) => '<rt>$r</rt>').join();
      buf.writeln(
        '  <p id="m$id">【M$id】彼の'
        '<ruby>$rb<rtc>$rt</rtc></ruby>'
        'は、周囲の誰もが認めるところだった。年月を重ねるごとに、'
        'その姿はいっそう際立っていった。</p>',
      );
    }
    return buf.toString();
  }

  /// Splits [reading] into [n] chunks so each <rb> base gets one <rt>.
  List<String> _splitReadingForBases(String reading, int n) {
    if (n <= 1) return <String>[reading];
    final chars = reading.split('');
    final per = (chars.length / n).ceil();
    final out = <String>[];
    for (int i = 0; i < n; i++) {
      final start = i * per;
      if (start >= chars.length) {
        out.add('');
        continue;
      }
      final end = ((i + 1) * per).clamp(0, chars.length);
      out.add(chars.sublist(start, end).join());
    }
    return out;
  }

  String _generateMixed(int count) {
    final buf = StringBuffer();
    int marker = 1;
    while (marker <= count) {
      final section = ((marker - 1) / 10).floor() + 1;
      final id = marker.toString().padLeft(3, '0');

      if (marker % 10 == 1) {
        buf.writeln('  <h2>セクション $section</h2>');
      }

      if (marker % 10 == 3) {
        buf.writeln(
          '  <blockquote><p id="m$id">【M$id】'
          '「${_jpTexts[(marker - 1) % _jpTexts.length]}」</p></blockquote>',
        );
      } else if (marker % 10 == 5) {
        buf.writeln('  <ul>');
        buf.writeln(
          '    <li><p id="m$id">【M$id】'
          '${_shortTexts[(marker - 1) % _shortTexts.length]}</p></li>',
        );
        marker++;
        if (marker <= count) {
          final id2 = marker.toString().padLeft(3, '0');
          buf.writeln(
            '    <li><p id="m$id2">【M$id2】'
            '${_shortTexts[(marker - 1) % _shortTexts.length]}</p></li>',
          );
        }
        buf.writeln('  </ul>');
      } else if (marker % 10 == 8) {
        buf.writeln('  <p id="m$id">【M$id】$_longText</p>');
      } else {
        final text = _jpTexts[(marker - 1) % _jpTexts.length];
        buf.writeln('  <p id="m$id">【M$id】$text</p>');
      }
      marker++;
    }
    return buf.toString();
  }

  String _buildChapter(String title, String body) {
    return '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xml:lang="ja" lang="ja">
<head>
  <meta charset="UTF-8"/>
  <title>$title</title>
  <link rel="stylesheet" type="text/css" href="stylesheet.css"/>
</head>
<body>
  <h1>$title</h1>
$body
</body>
</html>''';
  }

  static const _stylesheet = '''
body {
  font-family: serif;
  margin: 0;
  padding: 0;
}
h1 { font-size: 1.5em; margin-bottom: 1em; }
h2 { font-size: 1.2em; margin-top: 1.5em; margin-bottom: 0.5em; }
p { margin: 0.5em 0; }
blockquote { margin: 1em 2em; font-style: italic; }
svg { display: block; margin: 1em auto; max-width: 100%; }
''';

  Uint8List _utf8(String s) => Uint8List.fromList(utf8.encode(s));
}
