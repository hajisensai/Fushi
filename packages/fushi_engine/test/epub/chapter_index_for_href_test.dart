import 'package:fushi_engine/epub/epub_book.dart';
import 'package:test/test.dart';

/// 目录 / 链接 href 反查章号：语义与逐章线性扫描相同（精确优先、首个匹配优先、精确
/// 落空才折叠大小写），但每章路径只规范化一次——网文目录几百上千项，逐项扫章节表是
/// 平方级。
void main() {
  EpubChapter chapter(String href) => EpubChapter(
    id: href,
    href: href,
    mediaType: 'application/xhtml+xml',
    html: '',
  );

  test('精确优先于大小写折叠，重复路径取首个，找不到为 -1', () {
    final EpubBook book = EpubBook(
      title: 't',
      chapters: <EpubChapter>[
        chapter('OEBPS/A.xhtml'),
        chapter('OEBPS/a.xhtml'),
        chapter('OEBPS/./a.xhtml'),
        chapter('OEBPS/B.xhtml'),
      ],
    );
    expect(book.chapterIndexForHref('OEBPS/a.xhtml#x'), 1);
    expect(book.chapterIndexForHref('OEBPS/text/../A.xhtml'), 0);
    expect(book.chapterIndexForHref('oebps/b.XHTML'), 3);
    expect(book.chapterIndexForHref('oebps/A.XHTML'), 0);
    expect(book.chapterIndexForHref('nope.xhtml'), -1);
    expect(book.chapterIndexForHref(''), -1);
    expect(book.chapterIndexForHref(null), -1);
  });

  test('内链只认精确路径，不折叠大小写', () {
    final EpubBook book = EpubBook(
      title: 't',
      chapters: <EpubChapter>[chapter('OEBPS/A.xhtml')],
    );
    expect(
      book
          .resolveInternalLink('https://fushi.local/epub/OEBPS/A.xhtml#f')
          ?.chapterIndex,
      0,
    );
    expect(
      book.resolveInternalLink('https://fushi.local/epub/OEBPS/a.xhtml'),
      isNull,
    );
  });

  test('网文追加尾章之后反查得到新章', () {
    final EpubBook book = EpubBook(
      title: 't',
      chapters: <EpubChapter>[chapter('0.xhtml')],
    );
    expect(book.chapterIndexForHref('1.xhtml'), -1);
    expect(
      book.adoptTrailingChapters(
        EpubBook(
          title: 't',
          chapters: <EpubChapter>[chapter('0.xhtml'), chapter('1.xhtml')],
        ),
      ),
      isTrue,
    );
    expect(book.chapterIndexForHref('1.xhtml'), 1);
  });

  test('每章 href 至多读一次，与反查次数无关', () {
    int reads = 0;
    final EpubBook book = EpubBook(
      title: 't',
      chapters: <EpubChapter>[
        for (int i = 0; i < 300; i++)
          _CountingChapter('$i.xhtml', () => reads++),
      ],
    );
    for (int i = 0; i < 300; i++) {
      expect(book.chapterIndexForHref('$i.xhtml'), i);
    }
    expect(reads, 300);
  });
}

class _CountingChapter extends EpubChapter {
  _CountingChapter(String href, this._onRead)
    : super(id: href, href: href, mediaType: 'application/xhtml+xml', html: '');

  final void Function() _onRead;

  @override
  String get href {
    _onRead();
    return super.href;
  }
}
