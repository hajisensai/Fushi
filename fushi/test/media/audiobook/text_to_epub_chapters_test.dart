// TXT 按章切书：目录是真章名、正文一字不丢、老书的阅读位置不受影响。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/audiobook/text_to_epub.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xml/xml.dart';

import '../../helpers/epub_zip_reader.dart';

const String _title = '死亡万花筒';

String _para(int n) => '　　林秋石看了看第$n扇门，<犹豫> & 沉默。';

String _bookText({int paragraphs = 40}) => <String>[
  '《$_title》作者：某某',
  '',
  '文案',
  '故事由此开始。',
  '',
  '第一卷 门内',
  '第1章 初入门内',
  for (int i = 0; i < paragraphs; i++) _para(i),
  '',
  '第2章 铁门和钥匙',
  for (int i = 0; i < paragraphs; i++) _para(i),
  '',
  '第二卷 门外',
  '第3章 苦夜',
  for (int i = 0; i < paragraphs; i++) _para(i),
].join('\n');

Uint8List _convert(
  String text, {
  TextBookSplit split = TextBookSplit.byChapter,
  String extension = 'txt',
}) => TextToEpub.convertText(
  content: text,
  title: _title,
  language: BookLanguageEvidence.none,
  split: split,
  extension: extension,
);

/// 所有 spine 文档的正文文字，去掉空白。
String _visibleText(EpubZipReader reader, String stem) {
  final StringBuffer out = StringBuffer();
  for (int i = 1; reader['OEBPS/$stem-$i.xhtml'] != null; i++) {
    final XmlDocument doc = XmlDocument.parse(reader['OEBPS/$stem-$i.xhtml']!);
    out.write(doc.findAllElements('body').single.innerText);
  }
  return out.toString().replaceAll(RegExp(r'\s+'), '');
}

void main() {
  late Directory tmp;
  late FushiDatabase db;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('txt_chapters_');
    EpubStorage.debugBaseDirectoryOverride = tmp.path;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    EpubStorage.debugBaseDirectoryOverride = null;
    tmp.deleteSync(recursive: true);
  });

  Future<EpubBookRow> importBook(Uint8List bytes) async {
    final String key = await EpubImporter.import(
      db: db,
      bytes: bytes,
      fileName: '$_title.epub',
    );
    return (await db.getEpubBook(key))!;
  }

  test('阅读器读到的目录是真章名，章挂在卷下，文案归在书名下', () async {
    final EpubBookRow row = await importBook(_convert(_bookText()));
    final EpubBook book = EpubParser.parseFromExtracted(
      rootRegistry.localPathOrEmpty(row.extractDir),
    );
    expect(book.toc.map((EpubTocItem e) => e.label), <String>[
      _title,
      '第一卷 门内',
      '第二卷 门外',
    ]);
    expect(book.toc[1].children.map((EpubTocItem e) => e.label), <String>[
      '第1章 初入门内',
      '第2章 铁门和钥匙',
    ]);
    expect(book.toc[2].children.single.label, '第3章 苦夜');
    // 每一条都指向自己的文档。
    final List<int> targets = <int>[
      for (final EpubTocItem e in book.toc) ...<int>[
        book.chapterIndexForHref(e.href),
        for (final EpubTocItem c in e.children)
          book.chapterIndexForHref(c.href),
      ],
    ];
    expect(targets, <int>[0, 1, 2, 3, 4, 5]);
  });

  test('NCX 与 nav 同样分级', () {
    final XmlDocument ncx = XmlDocument.parse(
      EpubZipReader(_convert(_bookText()))['OEBPS/toc.ncx']!,
    );
    final Iterable<XmlElement> points = ncx.findAllElements('navPoint');
    expect(points.map((XmlElement e) => e.getAttribute('playOrder')), <String>[
      '1',
      '2',
      '3',
      '4',
      '5',
      '6',
    ]);
    expect(
      ncx.findAllElements('navMap').single.findElements('navPoint'),
      hasLength(3),
    );
    expect(
      ncx
          .findAllElements('meta')
          .firstWhere((XmlElement e) => e.getAttribute('name') == 'dtb:depth')
          .getAttribute('content'),
      '2',
    );
  });

  test('正文一字不丢', () {
    final String text = _bookText();
    expect(
      _visibleText(EpubZipReader(_convert(text)), 'section'),
      text.replaceAll(RegExp(r'\s+'), ''),
    );
  });

  test('超长的一章仍按上限切开，目录只有一条', () {
    final String text = _bookText(paragraphs: 3000);
    final EpubZipReader reader = EpubZipReader(_convert(text));
    final Iterable<String> documents = reader.names.where(
      (String n) => n.startsWith('OEBPS/section-'),
    );
    expect(documents.length, greaterThan(6));
    for (final String name in documents) {
      final String body = RegExp(
        r'<body>\n([\s\S]*?)</body>',
      ).firstMatch(reader[name]!)!.group(1)!;
      expect(body.length, lessThanOrEqualTo(TextToEpub.kMaxCharsPerChapter));
    }
    expect('<li>'.allMatches(reader['OEBPS/nav.xhtml']!), hasLength(6));
    expect(
      _visibleText(reader, 'section'),
      text.replaceAll(RegExp(r'\s+'), ''),
    );
  });

  test('认不出章节 / 不是 txt 时与按字数切一致', () {
    const String plain = '没有标题的一段。\n\n又一段。';
    expect(
      EpubZipReader(_convert(plain))['OEBPS/nav.xhtml'],
      EpubZipReader(
        _convert(plain, split: TextBookSplit.bySize),
      )['OEBPS/nav.xhtml'],
    );
    expect(
      EpubZipReader(_convert(_bookText(), extension: 'csv')).names,
      contains('OEBPS/chapter-1.xhtml'),
    );
  });

  test('按用户选的写法切', () {
    String nav(TextChapterRule rule) => EpubZipReader(
      TextToEpub.convertText(
        content: '甲乙\n\n== 起 ==\n正文\n== 落 ==\n正文\n第1章 无关',
        title: _title,
        language: BookLanguageEvidence.none,
        split: TextBookSplit.byChapter,
        chapterRule: rule,
      ),
    )['OEBPS/nav.xhtml']!;
    final String custom = nav(const TextChapterRule.custom(r'^==.+==$'));
    expect(custom, contains('>== 起 ==</a>'));
    expect(custom, isNot(contains('第1章')));
    expect(
      nav(const TextChapterRule(TextChapterFormat.none)),
      contains('>Chapter 1</a>'),
    );
  });

  group('阅读位置', () {
    List<Object?> chaptersOf(EpubBookRow row) =>
        jsonDecode(row.chaptersJson) as List<Object?>;

    void loseFiles(EpubBookRow row) => Directory(
      rootRegistry.localPathOrEmpty(row.extractDir),
    ).deleteSync(recursive: true);

    test('库里没有这本书，或有且能打开：按章切', () async {
      expect(await textBookSplitFor(db, _title), TextBookSplit.byChapter);
      await importBook(_convert(_bookText(), split: TextBookSplit.bySize));
      expect(await textBookSplitFor(db, _title), TextBookSplit.byChapter);
    });

    test('再导入一次是另一本，原书的章节结构不动', () async {
      final EpubBookRow old = await importBook(
        _convert(_bookText(), split: TextBookSplit.bySize),
      );
      final EpubBookRow added = await importBook(_convert(_bookText()));
      expect(added.bookKey, isNot(old.bookKey));
      final EpubBookRow after = (await db.getEpubBook(old.bookKey))!;
      expect(after.uid, old.uid);
      expect(after.chaptersJson, old.chaptersJson);
    });

    for (final TextBookSplit split in TextBookSplit.values) {
      test('正文丢了的书重新导入时保持原来的分法（${split.name}）', () async {
        final String text = _bookText(paragraphs: 3000);
        final EpubBookRow old = await importBook(_convert(text, split: split));
        expect(chaptersOf(old).length, greaterThan(1));
        loseFiles(old);

        final TextBookSplit chosen = await textBookSplitFor(db, _title);
        expect(chosen, split);
        final EpubBookRow restored = await importBook(
          _convert(text, split: chosen),
        );
        expect(restored.uid, old.uid);
        expect(restored.chaptersJson, old.chaptersJson);
      });
    }
  });
}
