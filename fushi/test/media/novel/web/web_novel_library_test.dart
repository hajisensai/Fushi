// 网页小说书：Rust 提取 / 连载会话（真原生库，fushi_web_core）→ 组装 EPUB → 入库 / 就地
// 重建 → 阅读器按需取下一章 → 开书前补「下一章」占位。用真实页面快照
// （native/fushi_web_core/tests/vectors/article/inputs/）驱动，入库 / 重建换成真解压的假实现
// （与 lnreader_online_book_test 同一做法），取页 / 取图换成测试缝。
//
// 🔴 本文件不调 `TestWidgetsFlutterBinding.ensureInitialized()`（同 lnreader_online_book_test）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/novel/online/lnreader_missing_images.dart';
import 'package:fushi/src/media/novel/online/lnreader_online_book.dart'
    show kLnReaderPendingChapterAttribute, lnReaderOnlineChapterFile;
import 'package:fushi/src/media/novel/online/online_novel_chapter_loader.dart';
import 'package:fushi/src/media/novel/online/online_novel_missing_images.dart';
import 'package:fushi/src/media/novel/web/web_novel_library.dart';
import 'package:fushi/src/media/novel/web/web_novel_page_fetcher.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_web_core/fushi_web_core.dart';
import 'package:fushi_web_core/testing.dart';
import 'package:path/path.dart' as p;

/// 1×1 PNG。
final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

void _unzipInto(Uint8List bytes, String dir) {
  for (final ArchiveFile file in ZipDecoder().decodeBytes(bytes)) {
    if (!file.isFile) continue;
    final File out = File(p.join(dir, file.name));
    out.parent.createSync(recursive: true);
    out.writeAsBytesSync(file.content as List<int>);
  }
}

class _FakeFetcher implements WebNovelPageFetcher {
  _FakeFetcher(this.pages);

  /// 请求的 URL → (返回的页, 最终地址)。
  final Map<String, WebNovelFetchedPage> pages;
  final List<String> requested = <String>[];

  @override
  Future<WebNovelFetchedPage> fetch(Uri url) async {
    requested.add(url.toString());
    final WebNovelFetchedPage? page = pages[url.toString()];
    if (page == null) throw WebNovelFetchException('no fixture for $url');
    return page;
  }

  int userAgentReads = 0;

  @override
  Future<String?> userAgent() async {
    userAgentReads++;
    return 'Browser/1';
  }
}

/// 浏览器预览的结果（[WebNovelLibrary.save] 的输入）。
typedef _Preview = ({
  WebNovelFetchedPage page,
  WebNovelSnapshot snapshot,
  int index,
  WebNovelChapterContent content,
  EpubBookRow? existing,
});

void main() {
  final Directory vectors = locateWebCoreVectors()!;
  Uint8List fixture(String name) =>
      File(p.join(vectors.path, 'article', 'inputs', name)).readAsBytesSync();

  const String ch1Url = 'https://ncode.syosetu.com/n9669bk/1/';
  const String ch2Url = 'https://ncode.syosetu.com/n9669bk/2/';
  const String ch10Url = 'https://ncode.syosetu.com/n9669bk/10/';
  const String pending = 'PENDING';
  const String nextTitle = 'NEXT';

  late Directory root;
  late FushiDatabase db;
  late int imports;
  late int rebuilds;

  /// 非 null 时，就地重建进来先完成 [rebuildEntered]、再等它放行（模拟浏览器并章
  /// 重建解压树正在进行）。
  Completer<void>? rebuildGate;
  Completer<void>? rebuildEntered;

  setUp(() async {
    imports = 0;
    rebuilds = 0;
    rebuildGate = null;
    rebuildEntered = null;
    root = await Directory.systemTemp.createTemp('web_novel_library_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });

  Future<RebuiltEpubTree> rebuildInPlace({
    required String epubFilePath,
    required String extractDir,
  }) async {
    rebuilds++;
    final Completer<void>? gate = rebuildGate;
    if (gate != null) {
      rebuildEntered?.complete();
      await gate.future;
    }
    Directory(extractDir).deleteSync(recursive: true);
    _unzipInto(File(epubFilePath).readAsBytesSync(), extractDir);
    final int count = Directory(p.join(extractDir, 'OEBPS'))
        .listSync()
        .where(
          (FileSystemEntity e) => p.basename(e.path).startsWith('chapter-'),
        )
        .length;
    return (
      chapterCount: count,
      chaptersJson: jsonEncode(<Object?>[
        for (int i = 0; i < count; i++)
          <String, Object?>{'href': 'OEBPS/chapter-${i + 1}.xhtml'},
      ]),
      coverPath: null,
      tocJson: null,
    );
  }

  WebNovelLibrary library({WebNovelImageFetch? fetchImage}) => WebNovelLibrary(
    database: db,
    fetchImage:
        fetchImage ??
        (Uri url, {required Uri referer, required String? userAgent}) async =>
            null,
    importEpub:
        ({
          required FushiDatabase db,
          required Uint8List bytes,
          required String fileName,
          required DuplicatePolicy policy,
        }) async {
          imports++;
          final String dir = p.join(root.path, 'book$imports');
          _unzipInto(bytes, dir);
          final int count = Directory(p.join(dir, 'OEBPS'))
              .listSync()
              .where(
                (FileSystemEntity e) =>
                    p.basename(e.path).startsWith('chapter-'),
              )
              .length;
          await db.insertEpubBook(
            EpubBooksCompanion.insert(
              bookKey: 'book$imports',
              title: p.basenameWithoutExtension(fileName),
              epubPath: fileName,
              extractDir: rootRegistry.toStored(dir),
              chapterCount: count,
              chaptersJson: '[]',
              importedAt: 0,
            ),
          );
          return 'book$imports';
        },
    rebuildInPlace: rebuildInPlace,
  );

  /// 浏览器动作的预览段：开会话（有书用书的快照）→ 喂页 → 落成正文。
  Future<_Preview> previewPage(
    WebNovelLibrary lib,
    Uint8List html,
    String url,
  ) async {
    final String workKey = WebArticleExtractor.workKeyForUrl(Uri.parse(url))!;
    final EpubBookRow? existing = await lib.findBook(workKey);
    final WebNovelSession session = WebNovelSession.open(
      snapshot: WebNovelSnapshot.tryParse(existing?.sourceMetadata)?.raw,
    );
    try {
      final WebNovelIngest ingest = await session.ingest(html, Uri.parse(url));
      expect(ingest.status.accepted, isTrue, reason: url);
      return (
        page: (html: html, url: Uri.parse(url), userAgent: null),
        snapshot: session.snapshot(),
        index: ingest.index!,
        content: await lib.materialize(ingest.article, userAgent: null),
        existing: existing,
      );
    } finally {
      session.close();
    }
  }

  /// 浏览器动作的确认段：落书。
  Future<({String bookKey, int chapterIndex})> commitPreview(
    WebNovelLibrary lib,
    _Preview preview,
  ) => lib.save(
    page: preview.page,
    snapshot: preview.snapshot,
    chapterIndex: preview.index,
    content: preview.content,
    pendingText: pending,
    nextChapterTitle: nextTitle,
    existing: preview.existing,
  );

  /// 浏览器动作的核心路径：预览后立刻确认。
  Future<String> readPage(
    WebNovelLibrary lib,
    String fixtureName,
    String url,
  ) async => (await commitPreview(
    lib,
    await previewPage(lib, fixture(fixtureName), url),
  )).bookKey;

  /// 第 2 话的页：用第 10 话的页冒充（会话只看 URL / 链接 / 指纹），正文改一句，
  /// 让内容指纹与真第 10 话不同（会话按 URL 或指纹去重）。
  Uint8List ch2Page() => Uint8List.fromList(
    utf8.encode(
      utf8
          .decode(fixture('syosetu_n9669bk_10.html'))
          .replaceAll('ゼニスの妊娠がわかった。', 'ノルンの誕生日だった。'),
    ),
  );

  String chapterText(EpubBookRow row, int index) => lnReaderOnlineChapterFile(
    rootRegistry.localPathOrEmpty(row.extractDir),
    index,
  ).readAsStringSync();

  test('新书：正文进第 1 章，末尾挂「下一章」占位，快照原样进书行', () async {
    final WebNovelLibrary lib = library();
    final String bookKey = await readPage(
      lib,
      'syosetu_n9669bk_1.html',
      ch1Url,
    );
    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    expect(imports, 1);
    expect(row.chapterCount, 2);
    final WebNovelSnapshot snapshot = WebNovelSnapshot.tryParse(
      row.sourceMetadata,
    )!;
    expect(snapshot.workKey, 'ncode.syosetu.com/n9669bk');
    expect(snapshot.tailNext, ch2Url);
    expect(chapterText(row, 0), contains('俺は34歳住所不定無職。'));
    expect(chapterText(row, 0), contains('<h2>プロローグ</h2>'));
    expect(chapterText(row, 1), contains(kLnReaderPendingChapterAttribute));
    expect(chapterText(row, 1), contains(pending));
    // 书名取作品名，dc:identifier 是作品身份。
    final String opf = File(
      p.join(
        rootRegistry.localPathOrEmpty(row.extractDir),
        'OEBPS',
        'content.opf',
      ),
    ).readAsStringSync();
    expect(opf, contains('web-novel:ncode.syosetu.com/n9669bk'));
    expect(opf, contains('無職転生'));
    expect(opf, contains('<dc:language>ja</dc:language>'));
  });

  test('同一部作品再点另一章：就地重建并章，已取过的章原样保留、书不变', () async {
    final WebNovelLibrary lib = library();
    final String bookKey = await readPage(
      lib,
      'syosetu_n9669bk_1.html',
      ch1Url,
    );
    final String again = await readPage(
      lib,
      'syosetu_n9669bk_10.html',
      ch10Url,
    );
    expect(again, bookKey);
    expect(imports, 1);
    expect(rebuilds, 1);
    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    final WebNovelSnapshot snapshot = WebNovelSnapshot.tryParse(
      row.sourceMetadata,
    )!;
    expect(snapshot.chapters.map((WebNovelChapter c) => c.url), <String>[
      ch1Url,
      ch10Url,
    ]);
    expect(chapterText(row, 0), contains('俺は34歳住所不定無職。'));
    expect(
      chapterText(row, 1),
      contains('<ruby>御神体<rp>(</rp><rt>パンツ</rt><rp>)</rp></ruby>'),
    );
    // 末章（第 10 话）的下一章是第 11 话：占位挂在第 3 项。
    expect(row.chapterCount, 3);
    expect(chapterText(row, 2), contains(kLnReaderPendingChapterAttribute));
  });

  test('阅读器读到「下一章」占位：无界面取页 → Rust 并章 → 写回正文与新快照；'
      '会话内就在 spine 末尾续挂新占位（novel-d6），与整本重建逐字一致', () async {
    final WebNovelLibrary lib = library();
    final String bookKey = await readPage(
      lib,
      'syosetu_n9669bk_1.html',
      ch1Url,
    );
    EpubBookRow row = (await db.getEpubBook(bookKey))!;
    // 第 2 话的页用第 10 话的快照内容冒充（会话只看 URL / 链接 / 指纹）。
    final _FakeFetcher fetcher = _FakeFetcher(<String, WebNovelFetchedPage>{
      ch2Url: (
        html: fixture('syosetu_n9669bk_10.html'),
        url: Uri.parse(ch2Url),
        userAgent: null,
      ),
    });
    final WebNovelChapterLoader loader = WebNovelChapterLoader(
      database: db,
      library: lib,
      fetcher: fetcher,
      bookKey: bookKey,
      extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
      pendingText: pending,
      nextChapterTitle: nextTitle,
    );
    final String placeholder = lnReaderOnlineChapterFile(
      rootRegistry.localPathOrEmpty(row.extractDir),
      1,
    ).path;
    expect(loader.chapterIndexForFile(placeholder), 1);
    final OnlineNovelChapterLoaded? loaded = await loader.ensureLoaded(
      placeholder,
    );
    expect(loaded?.index, 1);
    expect(fetcher.requested, <String>[ch2Url]);
    expect(
      chapterText(row, 1),
      isNot(contains(kLnReaderPendingChapterAttribute)),
    );
    expect(chapterText(row, 1), contains('ゼニスの妊娠がわかった。'));
    // 已是正文：再请求不取。
    expect(await loader.ensureLoaded(placeholder), isNull);

    row = (await db.getEpubBook(bookKey))!;
    // 新字数交回调用方（阅读器据此换掉内存里那一章的字数，BUG-4809），与写进
    // 书行的是同一个数，且不再是占位页的字数。
    final List<Object?> counts = jsonDecode(row.chaptersJson) as List<Object?>;
    expect(loaded?.characters, greaterThan(100));
    expect(
      loaded?.characters,
      (counts[1]! as Map<String, Object?>)['characters'],
    );
    final WebNovelSnapshot snapshot = WebNovelSnapshot.tryParse(
      row.sourceMetadata,
    )!;
    expect(snapshot.chapters.length, 2);
    expect(snapshot.tailNext, 'https://ncode.syosetu.com/n9669bk/11/');
    // novel-d6：spine 末尾已续挂新的「下一章」占位（不用重开书），且不是整本就地
    // 重建（阅读器正开着这棵解压树）。
    expect(rebuilds, 0);
    expect(row.chapterCount, 3);
    expect(chapterText(row, 2), contains(kLnReaderPendingChapterAttribute));
    expect(chapterText(row, 2), contains(pending));
    // 新的全书字数交回阅读器（据此把新章并进已打开的书），与书行一致。
    expect(loaded?.grownSpineCharacters, <int>[
      for (final Object? entry in counts)
        (entry! as Map<String, Object?>)['characters']! as int,
    ]);
    expect(loaded?.grownSpineCharacters, hasLength(3));

    // 开书补占位：已有占位，不再重建。
    final EpubBookRow? prepared = await prepareWebNovelBookForReading(
      database: db,
      row: row,
      pendingText: pending,
      nextChapterTitle: nextTitle,
      library: lib,
    );
    expect(prepared!.chapterCount, 3);
    expect(rebuilds, 0);

    // 会话内续挂出来的目录三件套 == 整本重建装出来的（除 OPF 修改时间）：
    // 刚取回那一章的目录标题已从占位标题换成章名，新占位在末尾。
    String package(String name) => File(
      p.join(rootRegistry.localPathOrEmpty(row.extractDir), 'OEBPS', name),
    ).readAsStringSync();
    String withoutModified(String opf) => opf.replaceFirst(
      RegExp(r'<meta property="dcterms:modified">[^<]*</meta>'),
      '',
    );
    final String grownNav = package('nav.xhtml');
    final String grownNcx = package('toc.ncx');
    final String grownOpf = withoutModified(package('content.opf'));
    expect(grownNav, isNot(contains('chapter-2.xhtml">$nextTitle<')));
    expect(grownNav, contains('chapter-3.xhtml">$nextTitle<'));
    // 补占位以书行当前状态为准：把书行 spine 改回「没有占位」逼它整本重建一次。
    await db.updateEpubBookMihonState(
      bookKey,
      sourceMetadata: row.sourceMetadata!,
      chapterCount: 2,
      chaptersJson: row.chaptersJson,
    );
    expect(
      await lib.ensureTrailingPlaceholder(
        row,
        pendingText: pending,
        nextChapterTitle: nextTitle,
      ),
      isTrue,
    );
    expect(rebuilds, 1);
    expect(package('nav.xhtml'), grownNav);
    expect(package('toc.ncx'), grownNcx);
    expect(withoutModified(package('content.opf')), grownOpf);
  });

  test('novel-d6：站点没给再下一章（tailNext 为空）时只改章名、不续挂占位', () async {
    final WebNovelLibrary lib = library();
    final String bookKey = await readPage(
      lib,
      'syosetu_n9669bk_1.html',
      ch1Url,
    );
    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    // 把书行快照里的 tailNext 换成最后一话（第 10 话的页本身没有下一话链接时
    // 会话给出 tailNext = null）：直接用第 10 话的页冒充末尾那一章。
    final WebNovelSnapshot snapshot = WebNovelSnapshot.tryParse(
      row.sourceMetadata,
    )!;
    expect(snapshot.tailNext, ch2Url);
    final _FakeFetcher fetcher = _FakeFetcher(<String, WebNovelFetchedPage>{
      ch2Url: (
        html: Uint8List.fromList(
          utf8.encode(
            utf8
                .decode(fixture('syosetu_n9669bk_10.html'))
                .replaceAll('/n9669bk/11/', '/n9669bk/'),
          ),
        ),
        url: Uri.parse(ch2Url),
        userAgent: null,
      ),
    });
    final OnlineNovelChapterLoaded? loaded =
        await WebNovelChapterLoader(
          database: db,
          library: lib,
          fetcher: fetcher,
          bookKey: bookKey,
          extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
          pendingText: pending,
          nextChapterTitle: nextTitle,
        ).ensureLoaded(
          lnReaderOnlineChapterFile(
            rootRegistry.localPathOrEmpty(row.extractDir),
            1,
          ).path,
        );
    expect(loaded?.index, 1);
    final EpubBookRow after = (await db.getEpubBook(bookKey))!;
    expect(WebNovelSnapshot.tryParse(after.sourceMetadata)!.tailNext, isNull);
    expect(after.chapterCount, 2);
    expect(loaded?.grownSpineCharacters, isNull);
    expect(
      lnReaderOnlineChapterFile(
        rootRegistry.localPathOrEmpty(row.extractDir),
        2,
      ).existsSync(),
      isFalse,
    );
    final String nav = File(
      p.join(
        rootRegistry.localPathOrEmpty(row.extractDir),
        'OEBPS',
        'nav.xhtml',
      ),
    ).readAsStringSync();
    expect(nav, isNot(contains('>$nextTitle<')));
  });

  test('BUG-4970：末尾「下一章」正文已写盘、书行（快照）没写上就中断：'
      '下次请求按快照判未取、重新取页把快照补齐，之后开书照常补新占位', () async {
    final WebNovelLibrary lib = library();
    final String bookKey = await readPage(
      lib,
      'syosetu_n9669bk_1.html',
      ch1Url,
    );
    final EpubBookRow before = (await db.getEpubBook(bookKey))!;
    expect(
      WebNovelSnapshot.tryParse(before.sourceMetadata)!.chapters,
      hasLength(1),
    );
    _FakeFetcher fetcherFor() => _FakeFetcher(<String, WebNovelFetchedPage>{
      ch2Url: (
        html: fixture('syosetu_n9669bk_10.html'),
        url: Uri.parse(ch2Url),
        userAgent: null,
      ),
    });
    final String placeholder = lnReaderOnlineChapterFile(
      rootRegistry.localPathOrEmpty(before.extractDir),
      1,
    ).path;
    final OnlineNovelChapterLoaded? first = await WebNovelChapterLoader(
      database: db,
      library: lib,
      fetcher: fetcherFor(),
      bookKey: bookKey,
      extractDir: rootRegistry.localPathOrEmpty(before.extractDir),
      pendingText: pending,
      nextChapterTitle: nextTitle,
    ).ensureLoaded(placeholder);
    expect(first?.index, 1);
    // 复现中断后的落盘状态：正文文件已换成正文，书行停在取章前（快照只有第 1 章、
    // `tailNext` 仍指着第 2 话，spine 仍是「第 1 章 + 占位」）。
    await db.updateEpubBookMihonState(
      bookKey,
      sourceMetadata: before.sourceMetadata!,
      chapterCount: before.chapterCount,
      chaptersJson: before.chaptersJson,
    );
    expect(
      chapterText(before, 1),
      isNot(contains(kLnReaderPendingChapterAttribute)),
    );

    // 重开书：书行 spine（2）比快照章数（1）多，补占位不动。
    final EpubBookRow stale = (await db.getEpubBook(bookKey))!;
    expect(
      await lib.ensureTrailingPlaceholder(
        stale,
        pendingText: pending,
        nextChapterTitle: nextTitle,
      ),
      isFalse,
    );

    // 阅读器请求第 2 章：文件虽已是正文，快照没有这一章 → 重新取页并章。
    final _FakeFetcher fetcher = fetcherFor();
    final OnlineNovelChapterLoaded? healed = await WebNovelChapterLoader(
      database: db,
      library: lib,
      fetcher: fetcher,
      bookKey: bookKey,
      extractDir: rootRegistry.localPathOrEmpty(stale.extractDir),
      pendingText: pending,
      nextChapterTitle: nextTitle,
    ).ensureLoaded(placeholder);
    expect(fetcher.requested, <String>[ch2Url]);
    expect(healed?.index, 1);
    // 第一次取章时续挂的占位已在 spine 里：追加重放不重复加，阅读器按章数判断不再并。
    expect(healed?.grownSpineCharacters, hasLength(3));
    final EpubBookRow repaired = (await db.getEpubBook(bookKey))!;
    final WebNovelSnapshot snapshot = WebNovelSnapshot.tryParse(
      repaired.sourceMetadata,
    )!;
    expect(snapshot.chapters, hasLength(2));
    expect(snapshot.tailNext, 'https://ncode.syosetu.com/n9669bk/11/');
    expect(chapterText(repaired, 1), contains('ゼニスの妊娠がわかった。'));

    // 快照补齐后照常追更：开书补上新的「下一章」占位。
    final EpubBookRow? prepared = await prepareWebNovelBookForReading(
      database: db,
      row: repaired,
      pendingText: pending,
      nextChapterTitle: nextTitle,
      library: lib,
    );
    expect(prepared!.chapterCount, 3);
    expect(
      chapterText(prepared, 2),
      contains(kLnReaderPendingChapterAttribute),
    );
  });

  test('已取过且快照里有的章：不取页', () async {
    final WebNovelLibrary lib = library();
    final String bookKey = await readPage(
      lib,
      'syosetu_n9669bk_1.html',
      ch1Url,
    );
    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    final _FakeFetcher fetcher = _FakeFetcher(<String, WebNovelFetchedPage>{});
    final WebNovelChapterLoader loader = WebNovelChapterLoader(
      database: db,
      library: lib,
      fetcher: fetcher,
      bookKey: bookKey,
      extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
      pendingText: pending,
      nextChapterTitle: nextTitle,
    );
    // 第 1 章：快照里有、文件是正文。
    expect(
      await loader.ensureLoaded(
        lnReaderOnlineChapterFile(
          rootRegistry.localPathOrEmpty(row.extractDir),
          0,
        ).path,
      ),
      isNull,
    );
    expect(fetcher.requested, isEmpty);
  });

  test('取回的是验证页 / 不是这一章：拒收，占位页原样保留', () async {
    final WebNovelLibrary lib = library();
    final String bookKey = await readPage(
      lib,
      'syosetu_n9669bk_1.html',
      ch1Url,
    );
    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    final WebNovelChapterLoader loader = WebNovelChapterLoader(
      database: db,
      library: lib,
      fetcher: _FakeFetcher(<String, WebNovelFetchedPage>{
        ch2Url: (
          html: Uint8List.fromList(
            utf8.encode('<html><body>Just a moment...</body></html>'),
          ),
          url: Uri.parse(ch2Url),
          userAgent: null,
        ),
      }),
      bookKey: bookKey,
      extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
      pendingText: pending,
      nextChapterTitle: nextTitle,
    );
    final String placeholder = lnReaderOnlineChapterFile(
      rootRegistry.localPathOrEmpty(row.extractDir),
      1,
    ).path;
    await expectLater(
      loader.ensureLoaded(placeholder),
      throwsA(isA<WebNovelChapterRejected>()),
    );
    expect(chapterText(row, 1), contains(kLnReaderPendingChapterAttribute));
    expect((await db.getEpubBook(bookKey))!.sourceMetadata, row.sourceMetadata);
  });

  test('正文图：取到的换成书内文件名，取不到的留缺图占位（原图地址 + 引用页）', () async {
    final Set<String?> userAgents = <String?>{};
    final WebNovelLibrary lib = library(
      fetchImage:
          (Uri url, {required Uri referer, required String? userAgent}) async {
            expect(referer.toString(), 'https://a.example/book/1/2.html');
            userAgents.add(userAgent);
            return url.path.endsWith('ok.png') ? _png : null;
          },
    );
    final WebArticle article = await WebArticleExtractor.extract(
      Uint8List.fromList(
        utf8.encode(
          '<html><body><div id="content">'
          '<p>挿絵の前の段落です。これはテスト用の本文で、二十文字を超えるように書いています。</p>'
          '<p><img src="/img/ok.png" alt="挿絵"></p>'
          '<p><img src="/img/missing.png"></p>'
          '<p>挿絵の後の段落です。こちらも十分な長さの本文を書いておきます。</p>'
          '</div></body></html>',
        ),
      ),
      Uri.parse('https://a.example/book/1/2.html'),
    );
    expect(article.images, hasLength(2));
    final WebNovelChapterContent content = await lib.materialize(
      article,
      userAgent: 'Page/1',
    );
    // cookie 来自显示这一页的浏览器，UA 要一起带（BUG-6386）。
    expect(userAgents, <String?>{'Page/1'});
    expect(content.images, hasLength(1));
    expect(content.images.single.mediaType, 'image/png');
    expect(content.images.single.fileName, startsWith('images/w'));
    expect(content.xhtml, contains('src="${content.images.single.fileName}"'));
    expect(content.xhtml, isNot(contains(kWebArticleImagePlaceholderPrefix)));
    final LnReaderMissingImage missing = parseLnReaderMissingImages(
      content.xhtml,
    ).single;
    expect(missing.url, 'https://a.example/img/missing.png');
    expect(missing.referer, 'https://a.example/book/1/2.html');
    expect(missing.fileName, webNovelImageKey(missing.url));
    expect(missing.tries, 1);
  });

  test('阅读器补取网页小说书的缺图：只重取图不重取页；补到后按格式定文件名、换回 <img>', () async {
    bool imageOk = false;
    final List<String> referers = <String>[];
    final Set<String?> userAgents = <String?>{};
    final WebNovelLibrary lib = library(
      fetchImage:
          (Uri url, {required Uri referer, required String? userAgent}) async {
            referers.add(referer.toString());
            userAgents.add(userAgent);
            return imageOk ? _png : null;
          },
    );
    final String bookKey = await readPage(
      lib,
      'syosetu_n9669bk_1.html',
      ch1Url,
    );
    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    // 第 1 章里放两张没取到的图：一张带引用页（新占位），一张没有（兜底用章节页）。
    final File file = lnReaderOnlineChapterFile(
      rootRegistry.localPathOrEmpty(row.extractDir),
      0,
    );
    const String withReferer = 'https://img.example/a.png';
    const String withoutReferer = 'https://img.example/b.png';
    final String markers =
        lnReaderMissingImageMarker(
          LnReaderMissingImage(
            fileName: webNovelImageKey(withReferer),
            url: withReferer,
            alt: '',
            tries: 1,
            referer: 'https://ref.example/page',
          ),
        ) +
        lnReaderMissingImageMarker(
          LnReaderMissingImage(
            fileName: webNovelImageKey(withoutReferer),
            url: withoutReferer,
            alt: '',
            tries: 1,
          ),
        );
    file.writeAsStringSync(
      file.readAsStringSync().replaceFirst('</section>', '$markers</section>'),
    );
    final _FakeFetcher fetcher = _FakeFetcher(<String, WebNovelFetchedPage>{});
    final WebNovelChapterLoader loader = WebNovelChapterLoader(
      database: db,
      library: lib,
      fetcher: fetcher,
      bookKey: bookKey,
      extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
      pendingText: pending,
      nextChapterTitle: nextTitle,
    );
    expect((await loader.missingImages(0)).count, 2);
    // 末尾「下一章」占位页：不算缺图。
    expect((await loader.missingImages(1)).count, 0);

    final OnlineNovelMissingImagesRetry failed = await loader
        .retryMissingImages(0, automatic: true);
    expect(failed.recovered, 0);
    expect(failed.remaining, 2);
    expect(referers, <String>['https://ref.example/page', ch1Url]);
    // 没有取页，UA 向浏览器要，一轮只问一次。
    expect(userAgents, <String?>{'Browser/1'});
    expect(fetcher.userAgentReads, 1);
    expect(
      parseLnReaderMissingImages(
        file.readAsStringSync(),
      ).map((LnReaderMissingImage image) => image.tries),
      <int>[2, 2],
    );

    imageOk = true;
    final OnlineNovelMissingImagesRetry recovered = await loader
        .retryMissingImages(0, automatic: false);
    expect(recovered.recovered, 2);
    expect(recovered.remaining, 0);
    final String xhtml = file.readAsStringSync();
    final String name = webNovelImageFileName(withReferer, 'image/png');
    expect(xhtml, contains('src="$name"'));
    expect(xhtml, isNot(contains(kLnReaderMissingImageAttribute)));
    expect(
      File(
        p.join(rootRegistry.localPathOrEmpty(row.extractDir), 'OEBPS', name),
      ).readAsBytesSync(),
      _png,
    );
    expect(fetcher.requested, isEmpty);
  });

  test('HBK-AUDIT-034：补取缺图的复核与写回进按书提交锁，'
      '不夹进整本重建「读旧树打包 → 换树」之间', () async {
    final WebNovelLibrary lib = library(
      fetchImage:
          (Uri url, {required Uri referer, required String? userAgent}) async =>
              _png,
    );
    final String bookKey = await readPage(
      lib,
      'syosetu_n9669bk_1.html',
      ch1Url,
    );
    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    final File file = lnReaderOnlineChapterFile(
      rootRegistry.localPathOrEmpty(row.extractDir),
      0,
    );
    const String imageUrl = 'https://img.example/a.png';
    final String marker = lnReaderMissingImageMarker(
      LnReaderMissingImage(
        fileName: webNovelImageKey(imageUrl),
        url: imageUrl,
        alt: '',
        tries: 1,
      ),
    );
    file.writeAsStringSync(
      file.readAsStringSync().replaceFirst('</section>', '$marker</section>'),
    );
    final String original = file.readAsStringSync();
    final WebNovelChapterLoader loader = WebNovelChapterLoader(
      database: db,
      library: lib,
      fetcher: _FakeFetcher(<String, WebNovelFetchedPage>{}),
      bookKey: bookKey,
      extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
      pendingText: pending,
      nextChapterTitle: nextTitle,
    );
    // 别的写方（如浏览器并章的整本重建）正持着这本书的提交锁。
    final Completer<void> held = Completer<void>();
    // 断言失败时也要放锁：锁是进程级的，不放会卡住后面用同一 bookKey 的用例。
    addTearDown(() {
      if (!held.isCompleted) held.complete();
    });
    final Future<void> holder = webNovelBookCommits.run(
      bookKey,
      () => held.future,
    );
    bool retryDone = false;
    final Future<OnlineNovelMissingImagesRetry> retrying = loader
        .retryMissingImages(0, automatic: false);
    unawaited(retrying.whenComplete(() => retryDone = true));
    final Stopwatch waited = Stopwatch()..start();
    while (!retryDone && webNovelBookCommits.queued(bookKey) < 2) {
      expect(waited.elapsed, lessThan(const Duration(seconds: 30)));
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    // 图已取回，但写回排在锁后：章节文件一个字没动。
    expect(retryDone, isFalse);
    expect(file.readAsStringSync(), original);

    held.complete();
    await holder;
    final OnlineNovelMissingImagesRetry recovered = await retrying;
    expect(recovered.recovered, 1);
    expect(recovered.remaining, 0);
    final String name = webNovelImageFileName(imageUrl, 'image/png');
    expect(file.readAsStringSync(), contains('src="$name"'));
    expect(webNovelBookCommits.queued(bookKey), 0);
  });

  test('只有网页小说书才有取章加载器（普通书 / LNReader 书为 null）', () async {
    final WebNovelLibrary lib = library();
    final String bookKey = await readPage(
      lib,
      'syosetu_n9669bk_1.html',
      ch1Url,
    );
    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    expect(
      webNovelChapterLoaderFor(
        row: row,
        extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
        database: db,
        pendingText: pending,
        nextChapterTitle: nextTitle,
      ),
      isNotNull,
    );
    final EpubBookRow plain = row.copyWith(
      sourceMetadata: const Value<String?>(null),
    );
    expect(
      webNovelChapterLoaderFor(
        row: plain,
        extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
        database: db,
        pendingText: pending,
        nextChapterTitle: nextTitle,
      ),
      isNull,
    );
    expect(
      await prepareWebNovelBookForReading(
        database: db,
        row: plain,
        pendingText: pending,
        nextChapterTitle: nextTitle,
      ),
      same(plain),
    );
  });

  test('HBK-AUDIT-034：浏览器预览期间阅读器追了新章，确认后在最新快照上重新并章，'
      '阅读器写进的章不被预览时的旧快照覆盖', () async {
    final WebNovelLibrary lib = library();
    final String bookKey = await readPage(
      lib,
      'syosetu_n9669bk_1.html',
      ch1Url,
    );
    // 浏览器里打开第 10 话：预览基于「只有第 1 话」的快照。
    final _Preview preview = await previewPage(
      lib,
      fixture('syosetu_n9669bk_10.html'),
      ch10Url,
    );
    expect(preview.index, 1);
    // 预览对话框开着时，阅读器读到末尾占位、追回第 2 话并提交。
    final EpubBookRow before = (await db.getEpubBook(bookKey))!;
    final OnlineNovelChapterLoaded? loaded =
        await WebNovelChapterLoader(
          database: db,
          library: lib,
          fetcher: _FakeFetcher(<String, WebNovelFetchedPage>{
            ch2Url: (html: ch2Page(), url: Uri.parse(ch2Url), userAgent: null),
          }),
          bookKey: bookKey,
          extractDir: rootRegistry.localPathOrEmpty(before.extractDir),
          pendingText: pending,
          nextChapterTitle: nextTitle,
        ).ensureLoaded(
          lnReaderOnlineChapterFile(
            rootRegistry.localPathOrEmpty(before.extractDir),
            1,
          ).path,
        );
    expect(loaded?.index, 1);

    // 用户确认预览。
    final ({String bookKey, int chapterIndex}) saved = await commitPreview(
      lib,
      preview,
    );
    expect(saved.bookKey, bookKey);
    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    final WebNovelSnapshot snapshot = WebNovelSnapshot.tryParse(
      row.sourceMetadata,
    )!;
    expect(snapshot.chapters.map((WebNovelChapter c) => c.url), <String>[
      ch1Url,
      ch2Url,
      ch10Url,
    ]);
    // 第 10 话在最新快照里的序号（开书跳转用它）。
    expect(saved.chapterIndex, 2);
    expect(chapterText(row, 1), contains('ノルンの誕生日だった。'));
    expect(chapterText(row, 2), contains('ゼニスの妊娠がわかった。'));
    expect(row.chapterCount, 4);
    expect(chapterText(row, 3), contains(kLnReaderPendingChapterAttribute));
  });

  test('HBK-AUDIT-034：浏览器并章正在重建解压树时阅读器追章，提交排在它之后、'
      '以并章后的书行为准，不把取回的章当成已被别的章占住的位置交回', () async {
    final WebNovelLibrary lib = library();
    final String bookKey = await readPage(
      lib,
      'syosetu_n9669bk_1.html',
      ch1Url,
    );
    final EpubBookRow before = (await db.getEpubBook(bookKey))!;
    final _Preview preview = await previewPage(
      lib,
      fixture('syosetu_n9669bk_10.html'),
      ch10Url,
    );
    rebuildGate = Completer<void>();
    rebuildEntered = Completer<void>();
    final Future<({String bookKey, int chapterIndex})> saving = commitPreview(
      lib,
      preview,
    );
    await rebuildEntered!.future;

    bool loaderDone = false;
    final Future<OnlineNovelChapterLoaded?> loading =
        WebNovelChapterLoader(
          database: db,
          library: lib,
          fetcher: _FakeFetcher(<String, WebNovelFetchedPage>{
            ch2Url: (html: ch2Page(), url: Uri.parse(ch2Url), userAgent: null),
          }),
          bookKey: bookKey,
          extractDir: rootRegistry.localPathOrEmpty(before.extractDir),
          pendingText: pending,
          nextChapterTitle: nextTitle,
        ).ensureLoaded(
          lnReaderOnlineChapterFile(
            rootRegistry.localPathOrEmpty(before.extractDir),
            1,
          ).path,
        );
    unawaited(loading.whenComplete(() => loaderDone = true));
    // 等阅读器的提交排进这本书的提交队列（不串行的实现会不等、直接写完）。
    final Stopwatch waited = Stopwatch()..start();
    while (!loaderDone && webNovelBookCommits.queued(bookKey) < 2) {
      expect(waited.elapsed, lessThan(const Duration(seconds: 30)));
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    rebuildGate!.complete();
    final ({String bookKey, int chapterIndex}) saved = await saving;
    final OnlineNovelChapterLoaded? loaded = await loading;

    final EpubBookRow row = (await db.getEpubBook(bookKey))!;
    final WebNovelSnapshot snapshot = WebNovelSnapshot.tryParse(
      row.sourceMetadata,
    )!;
    expect(snapshot.chapters.map((WebNovelChapter c) => c.url), <String>[
      ch1Url,
      ch10Url,
    ]);
    expect(saved.chapterIndex, 1);
    // 第 2 项已是浏览器并进的第 10 话：阅读器那次取回的第 2 话不能当作第 2 项交回
    // （否则阅读器内存里的字数 / spine 与盘上、书行都对不上）。
    expect(loaded, isNull);
    expect(chapterText(row, 1), contains('ゼニスの妊娠がわかった。'));
    expect(chapterText(row, 1), isNot(contains('ノルンの誕生日だった。')));
    expect(webNovelBookCommits.queued(bookKey), 0);
  });

  test('HBK-AUDIT-040：追章只重数这一章与新占位的字数，其余章沿用书行里的'
      '（不重读整本正文）', () async {
    final WebNovelLibrary lib = library();
    final String bookKey = await readPage(
      lib,
      'syosetu_n9669bk_1.html',
      ch1Url,
    );
    EpubBookRow row = (await db.getEpubBook(bookKey))!;
    // 书行换成真实导入口径的 chaptersJson（测试的假重建不数字数）。
    final RebuiltEpubTree reparsed = await EpubImporter.reparseExtractedBook(
      rootRegistry.localPathOrEmpty(row.extractDir),
    );
    await db.updateEpubBookMihonState(
      bookKey,
      sourceMetadata: row.sourceMetadata!,
      chapterCount: reparsed.chapterCount,
      chaptersJson: reparsed.chaptersJson,
    );
    int charactersOf(String chaptersJson, int index) =>
        ((jsonDecode(chaptersJson) as List<Object?>)[index]!
                as Map<String, Object?>)['characters']!
            as int;
    final int firstCount = charactersOf(reparsed.chaptersJson, 0);
    expect(firstCount, greaterThan(100));
    // 第 1 章的文件被改大、书行没变：追章后它的字数仍是书行里的，说明没被重读。
    final File first = lnReaderOnlineChapterFile(
      rootRegistry.localPathOrEmpty(row.extractDir),
      0,
    );
    first.writeAsStringSync(
      first.readAsStringSync().replaceFirst(
        '</section>',
        '<p>${'あ' * 500}</p></section>',
      ),
    );

    final OnlineNovelChapterLoaded? loaded =
        await WebNovelChapterLoader(
          database: db,
          library: lib,
          fetcher: _FakeFetcher(<String, WebNovelFetchedPage>{
            ch2Url: (html: ch2Page(), url: Uri.parse(ch2Url), userAgent: null),
          }),
          bookKey: bookKey,
          extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
          pendingText: pending,
          nextChapterTitle: nextTitle,
        ).ensureLoaded(
          lnReaderOnlineChapterFile(
            rootRegistry.localPathOrEmpty(row.extractDir),
            1,
          ).path,
        );

    row = (await db.getEpubBook(bookKey))!;
    expect(row.chapterCount, 3);
    expect(charactersOf(row.chaptersJson, 0), firstCount);
    expect(loaded!.characters, greaterThan(100));
    expect(charactersOf(row.chaptersJson, 1), loaded.characters);
    expect(loaded.grownSpineCharacters, <int>[
      firstCount,
      loaded.characters!,
      charactersOf(row.chaptersJson, 2),
    ]);
  });
}
