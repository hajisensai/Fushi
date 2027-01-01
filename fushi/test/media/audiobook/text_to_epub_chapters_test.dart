// TXT 按章切书：目录是真章名、正文一字不丢、老书的阅读位置不受影响。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/epub/epub_toc_json.dart';
import 'package:fushi_engine/epub/opened_epub_book.dart';
import 'package:fushi_engine/epub/epub_extract_root.dart';
import 'package:fushi_engine/media/audiobook/text_chapter_preview.dart';
import 'package:fushi_engine/media/audiobook/text_to_epub.dart';
import 'package:fushi_engine/media/discovery/import/discovery_engine_importers.dart';
import 'package:fushi_engine/sync/epub_repackage.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:xml/xml.dart';

import '../../helpers/epub_zip_reader.dart';

const String _title = '死亡万花筒';

const TextChapterRule _bySize = TextChapterRule(TextChapterFormat.none);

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
  TextChapterRule rule = TextChapterRule.automatic,
  String extension = 'txt',
}) => TextToEpub.convertText(
  content: text,
  title: _title,
  language: BookLanguageEvidence.none,
  chapterRule: rule,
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
      EpubZipReader(_convert(plain, rule: _bySize))['OEBPS/nav.xhtml'],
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

    test('默认写法：只有同名书的正文丢了才用它存着的，其余为自动', () async {
      expect(await textChapterRuleFor(db, _title), TextChapterRule.automatic);
      const TextChapterRule custom = TextChapterRule.custom('^第.章');
      final EpubBookRow book = await importBook(
        _convert(_bookText(), rule: custom),
      );
      expect(await textChapterRuleFor(db, _title), TextChapterRule.automatic);
      loseFiles(book);
      expect(await textChapterRuleFor(db, _title), custom);
    });

    test('再导入一次是另一本，原书的章节结构不动', () async {
      final EpubBookRow old = await importBook(
        _convert(_bookText(), rule: _bySize),
      );
      final EpubBookRow added = await importBook(_convert(_bookText()));
      expect(added.bookKey, isNot(old.bookKey));
      final EpubBookRow after = (await db.getEpubBook(old.bookKey))!;
      expect(after.uid, old.uid);
      expect(after.chaptersJson, old.chaptersJson);
      expect(after.textChapterRule, old.textChapterRule);
    });

    /// 丢掉正文，再从没有写法可选的入口（服务端 / CLI / 下载入库）导入同一份 TXT。
    Future<EpubBookRow> reimport(EpubBookRow old, String text) async {
      loseFiles(old);
      final File txt = File(p.join(tmp.path, '$_title.txt'))
        ..writeAsStringSync(text);
      expect(await importDiscoveryText(db, txt.path), old.bookKey);
      return (await db.getEpubBook(old.bookKey))!;
    }

    const String custom = r'^【.+】$|"\\&<';
    for (final TextChapterRule rule in const <TextChapterRule>[
      TextChapterRule.automatic,
      TextChapterRule(TextChapterFormat.counted),
      TextChapterRule(TextChapterFormat.symbol),
      TextChapterRule.custom(custom),
      _bySize,
    ]) {
      test('正文丢了的书重新导入：章节、目录与写法都不变（${rule.format.name}）', () async {
        final String text = <String>[
          for (int i = 1; i <= 3; i++) ...<String>[
            '☆、符号$i',
            '第$i章 计数$i',
            '【自定$i】',
            for (int k = 0; k < 900; k++) _para(k),
          ],
        ].join('\n');
        final EpubBookRow old = await importBook(_convert(text, rule: rule));
        expect(TextChapterRule.tryDecode(old.textChapterRule), rule);
        expect(chaptersOf(old).length, greaterThan(1));

        final EpubBookRow restored = await reimport(old, text);
        expect(restored.uid, old.uid);
        expect(restored.chaptersJson, old.chaptersJson);
        expect(restored.tocJson, old.tocJson);
        expect(restored.textChapterRule, old.textChapterRule);
      });
    }

    test('存着编译不过的正则（外来书包带进来的）：当没存过，照样能恢复', () async {
      final EpubBookRow book = await importBook(_convert(_bookText()));
      await db.updateEpubBookChapters(
        book.bookKey,
        chapterCount: book.chapterCount,
        chaptersJson: book.chaptersJson,
        textChapterRule: const Value<String?>(
          '{"format":"custom","pattern":"("}',
        ),
      );
      final EpubBookRow restored = await reimport(book, _bookText());
      expect(restored.chaptersJson, book.chaptersJson);
      expect(
        TextChapterRule.tryDecode(restored.textChapterRule),
        TextChapterRule.automatic,
      );
    });

    test('v194 之前导入的书没存写法：结果与以前一样，恢复后补记用过的写法', () async {
      final String text = _bookText(paragraphs: 3000);
      for (final TextChapterRule rule in const <TextChapterRule>[
        TextChapterRule.automatic,
        _bySize,
      ]) {
        final EpubBookRow book = await importBook(_convert(text, rule: rule));
        await db.updateEpubBookChapters(
          book.bookKey,
          chapterCount: book.chapterCount,
          chaptersJson: book.chaptersJson,
          textChapterRule: const Value<String?>(null),
        );
        final EpubBookRow restored = await reimport(book, text);
        expect(restored.chaptersJson, book.chaptersJson);
        expect(TextChapterRule.tryDecode(restored.textChapterRule), rule);
        await db.deleteEpubBook(book.bookKey);
      }
    });

    test('正文换成不是 TXT 转的 EPUB 后不再带着旧写法', () async {
      final EpubBookRow old = await importBook(_convert(_bookText()));
      loseFiles(old);
      final EpubBookRow restored = await importBook(
        _convert('<p>甲</p>', extension: 'html'),
      );
      expect(restored.uid, old.uid);
      expect(restored.textChapterRule, isNull);
    });
  });

  test('库里的目录与包里一样分级；OPF 坏了按库里的目录打开，卷还在', () async {
    final EpubBookRow row = await importBook(_convert(_bookText()));
    final String dir = rootRegistry.localPathOrEmpty(row.extractDir);
    expect(
      row.tocJson,
      encodeEpubTocJson(EpubParser.parseFromExtracted(dir).toc),
    );
    expect(decodeEpubTocJson(row.tocJson)[1].children, hasLength(2));

    File(p.join(dir, 'OEBPS', 'content.opf')).writeAsStringSync('<broken');
    final OpenedEpubBook opened = OpenedEpubBook.openSync(
      root: EpubExtractRoot(dir),
      stored: row,
      untitledTitle: '',
    );
    expect(opened.source, EpubOpenSource.storedMetadata);
    expect(encodeEpubTocJson(opened.book.toc), row.tocJson);
  });

  test('互联 / 云同步 / 服务端传的书包带着写法：对端导入后目录与写法一致', () async {
    final EpubBookRow row = await importBook(
      _convert(_bookText(), rule: const TextChapterRule.custom('^第.章')),
    );
    final String package = p.join(tmp.path, 'peer.epub');
    expect(
      await repackageExtractedEpub(
        rootRegistry.localPathOrEmpty(row.extractDir),
        package,
      ),
      isTrue,
    );
    final FushiDatabase peer = FushiDatabase.forTesting(
      NativeDatabase.memory(),
    );
    addTearDown(peer.close);
    EpubStorage.debugBaseDirectoryOverride = p.join(tmp.path, 'peer');
    final EpubBookRow received = (await peer.getEpubBook(
      await EpubImporter.importFromFile(db: peer, filePath: package),
    ))!;
    expect(received.textChapterRule, row.textChapterRule);
    expect(received.tocJson, row.tocJson);
    expect(received.chaptersJson, row.chaptersJson);
  });

  test('停不下来的正则：转换到时间就报错，不换成别的写法', () async {
    await expectLater(
      TextToEpub.convertTextInBackground(
        content: '第一章\n${'a' * 60}!\n第二章',
        title: _title,
        language: BookLanguageEvidence.none,
        chapterRule: const TextChapterRule.custom(r'^(a+)+$'),
        timeout: const Duration(milliseconds: 500),
      ),
      throwsA(isA<TextChapterPatternTooSlowException>()),
    );
  });

  test('后台转换与同步转换认的章相同（自定义正则）', () async {
    const TextChapterRule rule = TextChapterRule.custom('^第.章');
    final EpubBookRow sync = await importBook(
      _convert(_bookText(), rule: rule),
    );
    final EpubBookRow background = await importBook(
      await TextToEpub.convertTextInBackground(
        content: _bookText(),
        title: _title,
        language: BookLanguageEvidence.none,
        chapterRule: rule,
      ),
    );
    expect(background.chaptersJson, sync.chaptersJson);
    expect(background.tocJson, sync.tocJson);
  });

  test('写法的存法：读不懂的当没存过', () {
    for (final String? bad in <String?>[
      null,
      '',
      '[]',
      '{"format":"future"}',
      '{"format":"custom"}',
      '{"format":"custom","pattern":""}',
      '{"format":3}',
    ]) {
      expect(TextChapterRule.tryDecode(bad), isNull, reason: '$bad');
    }
  });
}
