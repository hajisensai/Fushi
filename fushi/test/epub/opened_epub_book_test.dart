import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart' show EpubBookRow, rootRegistry;
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_extract_root.dart';
import 'package:fushi_engine/epub/opened_epub_book.dart';
import 'package:path/path.dart' as p;

/// 架构重构 G5：开书、回退建书、路径解析收成 [OpenedEpubBook] + [EpubExtractRoot]，
/// 阅读器页面不再自己做。这里真跑三条开书路径与越界解析器。
///
/// 回退路径曾在页面私有方法里（`_buildBookFromDb` / `_buildLegacyBook`），只能用源码
/// 守卫钉「coverHref 有没有透传」（TODO-1299 / BUG-595）；现在是引擎里的纯函数，直接
/// 断言建出来的书。
void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('opened_epub_book_');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  void write(String rel, String content) {
    final File f = File(p.join(dir.path, rel));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(content);
  }

  String chapter(String body) =>
      '<html xmlns="http://www.w3.org/1999/xhtml"><body><p>$body</p></body></html>';

  EpubBookRow row({
    required String chaptersJson,
    String? coverPath,
    String? tocJson,
  }) => EpubBookRow(
    bookKey: 'k',
    uid: 'u',
    title: 'Stored Title',
    author: 'Stored Author',
    coverPath: coverPath,
    epubPath: '/x.epub',
    extractDir: rootRegistry.toStored(dir.path),
    chapterCount: 2,
    chaptersJson: chaptersJson,
    tocJson: tocJson,
    importedAt: 1,
    completedStampAt: 0,
    format: 'epub',
  );

  group('EpubExtractRoot', () {
    test('resolve 保留大小写、拒绝逃出解压根的 href', () {
      final EpubExtractRoot root = EpubExtractRoot(dir.path);
      final EpubResolvedPath? inside = root.resolve('OEBPS/Text/Dick_x.htm');
      expect(inside, isNotNull);
      // BUG-1218：真实路径不能被 canonicalize 折成小写（大小写敏感平台会 404）。
      expect(
        inside!.path,
        p.normalize(p.join(dir.path, 'OEBPS/Text/Dick_x.htm')),
      );
      expect(root.relativeHref(inside), 'OEBPS/Text/Dick_x.htm');
      expect(root.resolve('../outside.xhtml'), isNull);
      expect(root.resolve('OEBPS/../../outside.xhtml'), isNull);
      // 相对某个子目录（OPF 所在目录）解析也走同一条边界。
      final String opfDir = p.join(dir.path, 'OEBPS');
      expect(
        root.resolve('Text/a.xhtml', from: opfDir)?.path,
        p.normalize(p.join(opfDir, 'Text/a.xhtml')),
      );
      expect(root.resolve('../../x.xhtml', from: opfDir), isNull);
    });

    test('同一文件的不同写法解析成相等的键（LRU / 反查表命中）', () {
      final EpubExtractRoot root = EpubExtractRoot(dir.path);
      expect(root.resolve('OEBPS/a.xhtml'), root.resolve('OEBPS/./a.xhtml'));
      expect(
        root.resolve('OEBPS/a.xhtml'),
        root.resolve('OEBPS/Text/../a.xhtml'),
      );
    });
  });

  group('图片页结论随开书带回', () {
    const String plate = '<html><body><img src="p.jpg"/></body></html>';
    final String prose = '<html><body><p>${'字' * 40}</p></body></html>';

    OpenedEpubBook openPlates({required bool currentCounts}) {
      write('c0.xhtml', plate);
      write('c1.xhtml', prose);
      write('c2.xhtml', plate);
      write('p.jpg', 'x');
      return OpenedEpubBook.openSync(
        root: EpubExtractRoot(dir.path),
        stored: row(
          chaptersJson: jsonEncode(<Object?>[
            for (final (int i, int chars) in <(int, int)>[
              (0, 0),
              (1, 40),
              (2, 0),
            ])
              <String, Object?>{
                'id': 'c$i',
                'href': 'c$i.xhtml',
                'mediaType': 'application/xhtml+xml',
                'characters': chars,
                if (currentCounts) 'charCaliber': kChapterCharCountCaliber,
              },
          ]),
        ),
        untitledTitle: 'u',
      );
    }

    // 盘上文件删光还答得对 = 问的时候没有再读盘解析。
    test('字数口径过期（没有提示）的书：全部章开书时就有结论，正文不留在内存', () {
      final OpenedEpubBook opened = openPlates(currentCounts: false);
      expect(opened.storedCharCountsCurrent, isFalse);
      dir.deleteSync(recursive: true);
      expect(
        <bool>[for (int i = 0; i < 3; i++) opened.book.isImageOnlyChapter(i)],
        <bool>[true, false, true],
      );
      expect(opened.book.chapterImageSrcs(2), <String>['p.jpg']);
      expect(opened.book.chapters[1].html, isEmpty);
    });

    test('当前口径：字数够的正文章不扫，插图章照样带回', () {
      final OpenedEpubBook opened = openPlates(currentCounts: true);
      expect(opened.book.chapters[1].imageFacts, isNull);
      dir.deleteSync(recursive: true);
      expect(opened.book.isImageOnlyChapter(0), isTrue);
      expect(opened.book.isImageOnlyChapter(2), isTrue);
    });

    test('盘上那一章被换掉后结论重算；换掉之前起扫的结果不采用', () async {
      final OpenedEpubBook opened = openPlates(currentCounts: false);
      final EpubChapter chapter = opened.book.chapters[0];
      final EpubChapterImageFacts stale = chapter.imageFacts!;
      final int version = chapter.contentVersion;
      write('c0.xhtml', prose);
      chapter.discardCachedHtml();
      chapter.adoptImageFacts(stale, scannedVersion: version);
      expect(opened.book.isImageOnlyChapter(0), isFalse);
      expect(await opened.chapterImageSrcs(0), isEmpty);
    });

    test('一章读不出来：备结论时跳过它，其余章照常', () {
      final EpubBook book = EpubBook(
        title: 't',
        chapters: <EpubChapter>[
          _UnreadableChapter(),
          EpubChapter(
            id: 'c1',
            href: 'c1.xhtml',
            mediaType: 'application/xhtml+xml',
            html: plate,
          ),
        ],
      )..primeChapterImageFacts();
      expect(book.chapters[0].imageFacts, isNull);
      expect(book.chapters[1].imageFacts!.imageOnly, isTrue);
    });

    test('没扫过的章经后台取图片引用，记回章节', () async {
      final OpenedEpubBook opened = openPlates(currentCounts: true);
      write('c1.xhtml', '<html><body><p>字</p><img src="q.png"/></body></html>');
      expect(await opened.chapterImageSrcs(1), <String>['q.png']);
      expect(opened.book.chapters[1].imageFacts, isNotNull);
    });
  });

  test('chapterIndexContaining：首个含该句的章，跨过注音，找不到为 -1', () async {
    write('c0.xhtml', chapter('むかしむかし'));
    write('c1.xhtml', chapter('ある<ruby>所<rt>ところ</rt></ruby>にお爺さん'));
    write('c2.xhtml', chapter('ある所にお爺さん'));
    final OpenedEpubBook opened = OpenedEpubBook.openSync(
      root: EpubExtractRoot(dir.path),
      stored: null,
      untitledTitle: 'u',
    );
    expect(await opened.chapterIndexContaining('ある所にお爺さん'), 1);
    expect(await opened.chapterIndexContaining('どこにもない句'), -1);
  });

  group('OpenedEpubBook.openSync', () {
    test('OPF 解析失败 → 按书行元数据懒建书，带封面、mediaType 与目录', () {
      write('OEBPS/c1.xhtml', chapter('第一章の本文'));
      write('OEBPS/c2.xhtml', chapter('第二章'));
      final String chaptersJson = jsonEncode(<Object>[
        <String, Object>{
          'id': 'a',
          'href': 'OEBPS/c1.xhtml',
          // 与扩展名兜底（xhtml）不同，断言取的确是书行里存的值。
          'mediaType': 'text/html',
          'characters': 6,
        },
        <String, Object>{
          'id': 'b',
          'href': '../escape.xhtml',
          'mediaType': 'application/xhtml+xml',
          'characters': 0,
        },
      ]);
      final OpenedEpubBook opened = OpenedEpubBook.openSync(
        root: EpubExtractRoot(dir.path),
        stored: row(
          chaptersJson: chaptersJson,
          coverPath: 'OEBPS/cover.jpg',
          tocJson: jsonEncode(<Object>[
            <String, Object>{'title': '目次', 'href': 'OEBPS/c1.xhtml#s1'},
          ]),
        ),
        untitledTitle: 'Untitled',
      );
      expect(opened.source, EpubOpenSource.storedMetadata);
      final EpubBook book = opened.book;
      expect(book.title, 'Stored Title');
      // TODO-1299 / BUG-595：回退路径同样带书行封面，制卡才有书籍封面。
      expect(book.coverHref, 'OEBPS/cover.jpg');
      expect(book.chapters.map((EpubChapter c) => c.id), <String>['a', 'b']);
      expect(book.chapters.first.html, contains('第一章の本文'));
      // 越界 href 保留章节占位（章号不漂移），但不读解压根外的任何文件。
      expect(book.chapters[1].html, isEmpty);
      // BUG-1203：回退路径的 mediaType 与资源表同源。
      expect(book.mediaType('OEBPS/c1.xhtml'), 'text/html');
      expect(book.toc.single.href, 'OEBPS/c1.xhtml#s1');
      expect(opened.storedCharCounts, <int>[6, 0]);
      expect(opened.storedCharCountsCurrent, isFalse);
    });

    test('OPF 失败且没有可用书行 → 扫描解压目录，按路径自然序成章', () {
      write('Text/p10.xhtml', chapter('十'));
      write('Text/p2.xhtml', chapter('二'));
      write('Text/style.css', 'p{}');
      final OpenedEpubBook opened = OpenedEpubBook.openSync(
        root: EpubExtractRoot(dir.path),
        stored: row(chaptersJson: 'not json', coverPath: 'cover.png'),
        untitledTitle: 'Untitled',
      );
      expect(opened.source, EpubOpenSource.directoryScan);
      expect(opened.book.title, 'Untitled');
      expect(opened.book.coverHref, 'cover.png');
      expect(opened.book.chapters.map((EpubChapter c) => c.href), <String>[
        'Text/p2.xhtml',
        'Text/p10.xhtml',
      ]);
      expect(opened.book.chapters.last.html, contains('十'));
      expect(opened.storedCharCounts, isNull);
    });

    test('没有书行也能开（目录扫描，无封面）', () {
      write('a.html', chapter('a'));
      final OpenedEpubBook opened = OpenedEpubBook.openSync(
        root: EpubExtractRoot(dir.path),
        stored: null,
        untitledTitle: 'Untitled',
      );
      expect(opened.source, EpubOpenSource.directoryScan);
      expect(opened.book.coverHref, isNull);
      expect(opened.book.chapters, hasLength(1));
      expect(opened.storedCharCountsCurrent, isFalse);
    });

    test('后台 isolate 开书与同步体结果一致', () async {
      write('a.html', chapter('a'));
      final OpenedEpubBook opened = await OpenedEpubBook.open(
        root: EpubExtractRoot(dir.path),
        stored: null,
        untitledTitle: 'Untitled',
      );
      expect(opened.book.chapters.single.href, 'a.html');
      expect(opened.root.directory, p.normalize(dir.path));
    });
  });

  test('tocAnchorCharOffsets：目录里没有锚点时直接给空表', () async {
    final EpubBook book = EpubBook(
      title: 't',
      chapters: <EpubChapter>[
        EpubChapter(
          id: 'c',
          href: 'c.xhtml',
          mediaType: 'application/xhtml+xml',
          html: chapter('abc'),
          spineIndex: 0,
        ),
      ],
      toc: <EpubTocItem>[EpubTocItem(label: 'c', href: 'c.xhtml')],
    );
    expect(await OpenedEpubBook.tocAnchorCharOffsets(book), isEmpty);
  });
}

/// 盘上文件在、但读不出来（权限 / 坏块）的章。
class _UnreadableChapter extends EpubChapter {
  _UnreadableChapter()
    : super(
        id: 'c0',
        href: 'c0.xhtml',
        mediaType: 'application/xhtml+xml',
        html: '',
      );

  @override
  String get transientHtml => throw const FileSystemException('denied');
}
