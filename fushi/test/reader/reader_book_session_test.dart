import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/kavita/kavita_open_books.dart';
import 'package:fushi/src/pages/implementations/reader_fushi/controllers/reader_book_session.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_extract_root.dart';

/// G6：小说阅读器开书会话（[ReaderBookSession]）的行为。依赖真实解析书的部分
/// （压平目录 / 锚点偏移 / 拼合表）只验「书没开好」时的边界；字数换表账见
/// reader_online_chapter_char_count_test。
void main() {
  late FushiDatabase db;
  late ReaderBookSession session;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    session = ReaderBookSession(bookKey: 'book-g6', database: db);
  });

  tearDown(() async {
    session.dispose();
    await db.close();
  });

  test('beginBook 换根换 uid，空 uid 视同缺失', () {
    final EpubExtractRoot a = EpubExtractRoot('/tmp/a');
    final EpubExtractRoot b = EpubExtractRoot('/tmp/b');
    session.beginBook(root: a, uid: '', format: null);
    expect(session.uid, isNull);
    expect(session.root, same(a));
    expect(session.extractDir, a.directory);
    session.beginBook(root: b, uid: 'uid-b', format: null);
    expect(session.uid, 'uid-b');
    expect(session.extractDir, b.directory);
    expect(session.book, isNull, reason: '解析完成前没有书');
  });

  test('beginBook 作废上一本的字数口径与换表账', () {
    session.markCharCountsCurrent();
    expect(session.charCountsCurrent, isTrue);
    session.beginBook(root: EpubExtractRoot('/tmp/a'), uid: 'u', format: null);
    expect(session.charCountsCurrent, isFalse);
    expect(session.charCountAdoption.hasDeferred, isFalse);
    expect(session.onlineChapterLoader, isNull);
    expect(session.missingImages, isNull);
  });

  test('adoptOnline 先装加载器，再按加载器建缺图补取', () {
    session.beginBook(root: EpubExtractRoot('/tmp/a'), uid: 'u', format: null);
    int asked = 0;
    session.adoptOnline(
      chapterLoader: null,
      missingImagesFor: (Object? loader) {
        asked++;
        expect(loader, isNull);
        return null;
      },
    );
    expect(asked, 1);
    expect(session.missingImages, isNull);
  });

  test('内容语言：本书自带 > 全局默认，返回值报告是否变了', () {
    expect(
      session.setExplicitContentLanguage(null, globalDefault: 'ja'),
      isTrue,
    );
    expect(session.contentLanguage, 'ja');
    expect(session.refreshContentLanguage(globalDefault: 'ja'), isFalse);
    expect(
      session.setExplicitContentLanguage('zh-Hans', globalDefault: 'ja'),
      isTrue,
    );
    expect(session.contentLanguage, 'zh-Hans');
    expect(
      session.refreshContentLanguage(globalDefault: 'en'),
      isFalse,
      reason: '本书自带语言压过全局默认，改默认不影响',
    );
    session.setExplicitContentLanguage(null, globalDefault: 'en');
    expect(session.contentLanguage, 'en');
  });

  test('配对字幕书封面只在变了时报告', () {
    expect(session.adoptPairedSrtCover(null), isFalse);
    expect(session.adoptPairedSrtCover('/c.jpg'), isTrue);
    expect(session.adoptPairedSrtCover('/c.jpg'), isFalse);
  });

  test('Kavita 登记与释放配对，重复登记只算一次', () {
    session.markKavitaOpen();
    session.markKavitaOpen();
    expect(KavitaOpenBooks.isOpen('book-g6'), isTrue);
    session.releaseKavita(lastSection: 3);
    expect(KavitaOpenBooks.isOpen('book-g6'), isFalse);
    expect(session.kavitaSync, isNull);
    // 没登记过的释放是空操作。
    session.releaseKavita();
    expect(KavitaOpenBooks.isOpen('book-g6'), isFalse);
  });

  test('书没开好时：目录缓存给空表、不采用锚点偏移、拼合表不建', () {
    int flattened = 0;
    expect(
      session.flatToc((_) {
        flattened++;
        return const [];
      }),
      isEmpty,
    );
    expect(flattened, 0);
    expect(session.tocAnchorCharOffsetFor(0, 'a'), isNull);
    session.rebuildSpreadMap(
      spreadMode: 'auto',
      spreadDirection: 'rtl',
      mergeImagePages: false,
    );
    expect(session.spreadMap, isNull);
    session.adoptEdgeMatchResults(const <int, bool>{1: true});
    expect(session.edgeMatchResults, const <int, bool>{1: true});
  });

  test('进度会话可换成 null（uid 缺失时位置读写跳过）', () {
    session.replaceProgress(null);
    expect(session.progress, isNull);
  });
}
