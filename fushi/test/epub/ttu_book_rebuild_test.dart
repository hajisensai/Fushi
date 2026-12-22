import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/external_reader_import/hoshi_position_mapping.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/epub/ttu_book_rebuild.dart';
import 'package:fushi_engine/media/import/generated_book_language.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart' as xml;

import '../sync/external_reader_import/ttu_export_fixture.dart';

const String _title = '吾輩は猫である';

Map<String, String> _textFiles(Uint8List epub) {
  final Archive archive = ZipDecoder().decodeBytes(epub);
  return <String, String>{
    for (final ArchiveFile f in archive.files)
      if (f.isFile &&
          (f.name.endsWith('.xhtml') ||
              f.name.endsWith('.opf') ||
              f.name.endsWith('.ncx') ||
              f.name.endsWith('.css')))
        f.name: utf8.decode(f.content as List<int>),
  };
}

TtuRebuiltBook _rebuild() => rebuildTtuBookAsEpub(
  readTtuBookDataZip(ttuBookDataZip(_title)),
  identifier: 'fushi-ttu-test',
  language: BookLanguageEvidence.none,
  modified: DateTime.utc(2026, 12, 18),
);

void main() {
  group('readTtuBookDataZip', () {
    test('reads staticdata, blobs and the root cover', () {
      final TtuBookData data = readTtuBookDataZip(ttuBookDataZip(_title));
      expect(data.title, _title);
      expect(data.sections.map((TtuBookSection s) => s.reference), <String>[
        'ttu-titlepage',
        'ttu-p-001',
        'ttu-p-002',
        'ttu-p-003',
      ]);
      expect(
        data.blobs.keys,
        containsAll(<String>['cover1.jpeg', 'images/a.png']),
      );
      expect(data.cover?.name, 'cover.jpeg');
      expect(data.characterCount, kTtuFixtureCharacters);
    });

    test('a zip without staticdata.json is not a ッツ book', () {
      final Archive archive = Archive()
        ..addFile(ArchiveFile('other.txt', 1, <int>[65]));
      expect(
        () => readTtuBookDataZip(
          Uint8List.fromList(ZipEncoder().encode(archive)!),
        ),
        throwsA(isA<TtuBookDataFormatException>()),
      );
    });
  });

  group('computeTtuSectionCharacters', () {
    test('empty-section weight floors count as zero', () {
      final List<({int start, int count})> spans = computeTtuSectionCharacters(
        readTtuBookDataZip(ttuBookDataZip(_title)).sections,
      );
      expect(spans, <({int start, int count})>[
        (start: 0, count: 0), // titlepage: weight 1, characters 0
        (start: 0, count: 18),
        (start: 18, count: 16),
        (start: kTtuChapter2Start, count: 48),
      ]);
    });

    test('a weight of 1 inside a group that adds up stays 1', () {
      const List<TtuBookSection> sections = <TtuBookSection>[
        TtuBookSection(
          reference: 'ttu-a',
          charactersWeight: 4,
          label: 'A',
          characters: 5,
        ),
        TtuBookSection(
          reference: 'ttu-b',
          charactersWeight: 1,
          parentChapter: 'ttu-a',
        ),
      ];
      expect(computeTtuSectionCharacters(sections).map((s) => s.count), <int>[
        4,
        1,
      ]);
    });
  });

  group('rebuildTtuBookAsEpub', () {
    test('one well-formed XHTML document per section, in spine order', () {
      final TtuRebuiltBook book = _rebuild();
      final Map<String, String> files = _textFiles(book.epub);
      expect(book.sections.map((TtuRebuiltSection s) => s.href), <String>[
        'OEBPS/text/titlepage.xhtml',
        'OEBPS/text/p-001.xhtml',
        'OEBPS/text/p-002.xhtml',
        'OEBPS/text/p-003.xhtml',
      ]);
      expect(book.sections.map((TtuRebuiltSection s) => s.manifestId), <String>[
        'titlepage',
        'p-001',
        'p-002',
        'p-003',
      ]);
      for (final TtuRebuiltSection s in book.sections) {
        // Throws on anything that is not well-formed XML.
        xml.XmlDocument.parse(files[s.href]!);
      }
      final String opf = files['OEBPS/content.opf']!;
      expect(
        RegExp(
          r'<itemref idref="([^"]+)"/>',
        ).allMatches(opf).map((Match m) => m[1]),
        <String>['titlepage', 'p-001', 'p-002', 'p-003'],
      );
      expect(book.characterCount, kTtuFixtureCharacters);
      expect(book.problems, isEmpty);
    });

    test('html / body classes come back, ッツ classes do not', () {
      final Map<String, String> files = _textFiles(_rebuild().epub);
      final String ch1 = files['OEBPS/text/p-001.xhtml']!;
      expect(ch1, contains('<html xmlns="http://www.w3.org/1999/xhtml"'));
      expect(ch1, contains('class="vrtl"'));
      expect(ch1, contains('<body class="p-text">'));
      expect(ch1, isNot(contains('ttu-')));
      expect(ch1, contains('href="book.css"'));
      expect(ch1, contains('<ruby>猫<rt>ねこ</rt></ruby>'));
      expect(files['OEBPS/text/titlepage.xhtml']!, isNot(contains('class=')));
    });

    test('blob placeholders become image resources', () {
      final TtuRebuiltBook book = _rebuild();
      final Map<String, String> files = _textFiles(book.epub);
      final Archive archive = ZipDecoder().decodeBytes(book.epub);
      final String cover = files['OEBPS/text/titlepage.xhtml']!;
      expect(cover, isNot(contains('data:image')));
      final String? coverHref = RegExp(
        r'xlink:href="(images/[^"]+)"',
      ).firstMatch(cover)?[1];
      expect(coverHref, isNotNull);
      expect(archive.findFile('OEBPS/text/$coverHref'), isNotNull);
      // Same blob twice (href and xlink:href) is one resource.
      expect(cover, contains('href="$coverHref"'));
      expect(
        files['OEBPS/text/p-002.xhtml']!,
        matches(RegExp(r'<img src="images/blob-\d+\.png" alt=""/>')),
      );
      final String css = files['OEBPS/text/book.css']!;
      expect(css, contains('url(images/blob-'));
      expect(css, contains('html.vrtl'));
      final String opf = files['OEBPS/content.opf']!;
      expect(opf, contains('properties="cover-image"'));
      expect(opf, contains('media-type="image/png"'));
    });

    test(
      'in-book links point at the right document; external links come back',
      () {
        final String ch2 = _textFiles(
          _rebuild().epub,
        )['OEBPS/text/p-003.xhtml']!;
        expect(ch2, contains('<a href="p-001.xhtml#ch1">'));
        expect(ch2, contains('<a href="http://example.com/x">'));
        expect(ch2, contains('<a href="#note">'));
      },
    );

    test('inline svg keeps its namespaces', () {
      final String cover = _textFiles(
        _rebuild().epub,
      )['OEBPS/text/titlepage.xhtml']!;
      expect(cover, contains('xmlns="http://www.w3.org/2000/svg"'));
      expect(cover, contains('xmlns:xlink="http://www.w3.org/1999/xlink"'));
      expect(cover, contains('viewBox="0 0 10 10"'));
    });

    test('labelled sections make the TOC; vertical text turns pages rtl', () {
      final Map<String, String> files = _textFiles(_rebuild().epub);
      final String opf = files['OEBPS/content.opf']!;
      expect(
        opf,
        contains('<spine toc="ncx" page-progression-direction="rtl">'),
      );
      final String ncx = files['OEBPS/toc.ncx']!;
      expect(
        RegExp(r'<text>([^<]+)</text>').allMatches(ncx).map((Match m) => m[1]),
        <String>[_title, 'Preface', '第一章', '第二章'],
      );
      expect(
        files['OEBPS/nav.xhtml']!,
        contains('<a href="text/p-003.xhtml">第二章</a>'),
      );
    });
  });

  // ッツ 不导出书的语言：按正文判，以前一律标日语。
  group('rebuilt book language', () {
    const String chinese = '我们今天去图书馆看书，然后一起吃晚饭。这本书很有意思，大家都喜欢。';
    const String english =
        'Once upon a time there was a fox who wanted the grapes.';

    Map<String, String> filesFor(
      String text, [
      BookLanguageEvidence language = BookLanguageEvidence.none,
    ]) => _textFiles(
      rebuildTtuBookAsEpub(
        TtuBookData(
          title: 'Book',
          styleSheet: '',
          elementHtml:
              '<div id="ttu-c1"><div class="ttu-book-html-wrapper">'
              '<div class="ttu-book-body-wrapper"><p>$text</p></div></div></div>',
          sections: <TtuBookSection>[
            TtuBookSection(reference: 'ttu-c1', charactersWeight: text.length),
          ],
          blobs: const <String, Uint8List>{},
        ),
        identifier: 'fushi-ttu-test',
        language: language,
      ).epub,
    );

    void expectLanguage(Map<String, String> files, String? tag) {
      expect(
        files['OEBPS/content.opf']!,
        contains('<dc:language>${tag ?? 'und'}</dc:language>'),
      );
      for (final String name in <String>[
        'OEBPS/text/c1.xhtml',
        'OEBPS/nav.xhtml',
      ]) {
        final String root = RegExp(
          r'<html[^>]*>',
        ).firstMatch(files[name]!)!.group(0)!;
        expect(
          root,
          tag == null
              ? isNot(contains('lang='))
              : contains(' xml:lang="$tag" lang="$tag"'),
          reason: name,
        );
      }
      if (tag == null) {
        expect(files['OEBPS/content.opf']!, isNot(contains('xml:lang')));
      }
    }

    test('Japanese text → ja', () {
      expectLanguage(filesFor('$kTtuChapter1。$kTtuChapter1b。'), 'ja');
    });

    test('Chinese text → zh, not ja', () {
      expectLanguage(filesFor(chinese), 'zh');
    });

    test('undecidable text → und and no lang', () {
      expectLanguage(filesFor(english), null);
    });

    test('a language the caller knows wins over the text', () {
      expectLanguage(
        filesFor(english, const BookLanguageEvidence(picked: 'fr')),
        'fr',
      );
    });
  });

  group('rebuilt EPUB through the importer', () {
    late Directory tempRoot;
    late FushiDatabase db;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('ttu_rebuild_');
      EpubStorage.debugBaseDirectoryOverride = p.join(tempRoot.path, 'books');
      db = FushiDatabase.forTesting(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
      EpubStorage.debugBaseDirectoryOverride = null;
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    });

    test('chapters line up with ッツ sections by href and manifest id', () async {
      final TtuRebuiltBook book = _rebuild();
      final File file = File(p.join(tempRoot.path, 'book.epub'))
        ..writeAsBytesSync(book.epub);
      final String key = await EpubImporter.importFromPath(
        db: db,
        filePath: file.path,
        fileName: '$_title.epub',
      );
      final EpubBookRow row = (await db.getEpubBook(key))!;
      expect(row.title, _title);
      final List<FushiChapterRef> chapters = parseFushiChapterRefs(
        row.chaptersJson,
      );
      expect(chapters.map((FushiChapterRef c) => c.href), <String>[
        for (final TtuRebuiltSection s in book.sections) s.href,
      ]);
      expect(chapters.map((FushiChapterRef c) => c.id), <String>[
        for (final TtuRebuiltSection s in book.sections) s.manifestId,
      ]);
      // Fushi's own count agrees with ッツ's on Japanese text (punctuation and
      // ruby readings excluded), section by section.
      expect(chapters[2].characters, 16);
      expect(chapters[1].characters, 18);
    });
  });
}
