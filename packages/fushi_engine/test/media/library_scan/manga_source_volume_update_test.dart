// BUG-6329（反馈 deFNprtjZ6）：已入库的漫画卷，来源里加页 / 换图 / 换包后重扫就地更新
// 页表，身份、进度、书签、收藏句与已有 OCR 都留着；没变的卷不重导、不下载。此前每条导入
// 路径（本地 / 远端 × 散图目录 / 压缩包 / mokuro，外加「仅索引」）只要认出「已在索引里」
// 就直接跳过，加进去的页永远扫不到。

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/library_scan/library_scan_host.dart';
import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart';
import 'package:fushi_engine/media/manga/manga_volume_update.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const String _remoteRoot = '/remote/manga';

/// 内容由 [seed] 决定的一张页图：不同 seed 是不同的图。
List<int> _png(int seed) {
  final img.Image image = img.Image(width: 8 + seed, height: 12);
  img.fill(image, color: img.ColorRgb8(seed * 20 % 256, 40, 90));
  return img.encodePng(image);
}

/// 把本地目录 [dir] 当成远端 [_remoteRoot] 的替身；ETag 由内容算，记下每次下载。
class _RemoteFs implements SourceFileSystem {
  _RemoteFs(this.dir);

  final Directory dir;
  final List<String> downloads = <String>[];

  String _local(String remote) => p.joinAll(<String>[
    dir.path,
    ...p.url.split(p.url.relative(remote, from: _remoteRoot)),
  ]);

  @override
  bool get isLocal => false;

  @override
  Future<List<SourceFileEntry>> listFiles(
    String dirPath, {
    bool recursive = false,
  }) async => <SourceFileEntry>[
    for (final FileSystemEntity e in Directory(
      _local(dirPath),
    ).listSync(recursive: recursive))
      if (e is File)
        SourceFileEntry(
          name: p.basename(e.path),
          path:
              '$_remoteRoot/${p.relative(e.path, from: dir.path).replaceAll(r'\', '/')}',
          isDirectory: false,
          etag: base64Encode(e.readAsBytesSync()).hashCode.toString(),
        ),
  ];

  @override
  Future<List<String>> listSiblingNames(String filePath) async =>
      const <String>[];

  @override
  Future<String> readText(String filePath) =>
      File(_local(filePath)).readAsString();

  @override
  Future<String> copyToLocal(String filePath, String destDir) async {
    downloads.add(p.url.basename(filePath));
    final String to = p.join(destDir, p.url.basename(filePath));
    File(_local(filePath)).copySync(to);
    return to;
  }
}

class _Host implements LibraryScanHost {
  static final SourceScanLocks _locks = SourceScanLocks();

  @override
  LibraryHost get host => LibraryHost.server;

  @override
  bool get claimsUnsourcedRows => true;

  @override
  SourceScanActivityPort get activity => _locks;

  @override
  SourceTransportPort get transport => const LocalOnlySourceTransport();

  @override
  Future<void> beforeScan() async {}

  @override
  Future<String?> ensureSourceAccess(SourceLibraryRow source) async => null;

  @override
  String blockedMessage(SourceScanBlock block) => block.wireValue;

  @override
  DelegatedSourceScan? delegatedScanner(SourceLibraryKind kind) => null;

  @override
  PdfImportPort? get pdf => null;

  @override
  PureAudioHandoffPort? get pureAudio => null;

  @override
  Future<void> Function(int collectionId, String discRootPath)?
  get applyDiscArtwork => null;

  @override
  void onVideoGrouped(List<int> collectionIds) {}

  @override
  String get preferredSubtitleLanguage => '';

  @override
  SourceMissingPrune get prune => const SourceMissingPrune();
}

void main() {
  late Directory tmp;
  late Directory lib;
  late FushiDatabase db;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('manga_update_');
    lib = Directory(p.join(tmp.path, 'lib'))..createSync();
    EpubStorage.debugBaseDirectoryOverride = p.join(tmp.path, 'books');
    enginePaths = FixedEnginePaths(documents: tmp, support: tmp, temp: tmp);
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });
  tearDown(() async {
    await db.close();
    EpubStorage.debugBaseDirectoryOverride = null;
    enginePaths = const UninstalledEnginePaths();
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄释放滞后，临时目录留给系统清。
    }
  });

  void page(String rel, int seed) =>
      File(p.joinAll(<String>[lib.path, ...rel.split('/')]))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(_png(seed));

  void cbz(String name, List<int> seeds) {
    final Archive archive = Archive();
    for (int i = 0; i < seeds.length; i++) {
      final List<int> bytes = _png(seeds[i]);
      archive.addFile(ArchiveFile('00${i + 1}.png', bytes.length, bytes));
    }
    File(
      p.join(lib.path, name),
    ).writeAsBytesSync(ZipEncoder().encode(archive)!);
  }

  void mokuro(String title, List<int> seeds, {String dir = ''}) {
    for (int i = 0; i < seeds.length; i++) {
      page('${dir}images/p$i.png', seeds[i]);
    }
    File(p.join(lib.path, '$dir$title.mokuro')).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'title': title,
        'pages': <Object?>[
          for (int i = 0; i < seeds.length; i++)
            <String, Object?>{
              'img_width': 8 + seeds[i],
              'img_height': 12,
              'img_path': 'images/p$i.png',
              'blocks': <Object?>[],
            },
        ],
      }),
    );
  }

  Future<int> addSource({bool remote = false, bool indexOnly = false}) =>
      db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Manga',
          mediaKind: 'manga',
          rootPath: remote ? _remoteRoot : lib.path,
          transport: Value<String>(remote ? 'sftp' : 'local'),
          configJson: Value<String?>(
            indexOnly ? configWithMangaIndex(null, true) : null,
          ),
          createdAt: 1,
        ),
      );

  Future<SourceLibraryRow> scan(int id, {SourceFileSystem? fs}) async {
    await SourceLibraryScanner(
      db,
      host: _Host(),
      transcribeAudiobook: null,
      requestVideoContentFullHash: () {},
    ).scan((await db.getMediaSourceById(id))!, fs: fs);
    return (await db.getMediaSourceById(id))!;
  }

  Future<EpubBookRow> onlyBook() async => (await db.getAllEpubBooks()).single;

  String dirOf(EpubBookRow row) =>
      rootRegistry.localPathOrEmpty(row.extractDir);

  File jsonOf(EpubBookRow row) => File(p.join(dirOf(row), row.epubPath));

  /// 每页的（文件名，页宽 = 哪张图，OCR 文字）。
  List<(String, int, String)> pagesOf(EpubBookRow row) =>
      <(String, int, String)>[
        for (final MokuroImage image in parseMangaJson(
          jsonOf(row).readAsStringSync(),
        ).images)
          (
            p.url.basename(image.url),
            image.size.width.toInt() - 8,
            image.blocks.map((MokuroBlock b) => b.lines.join()).join('|'),
          ),
      ];

  /// 给书的每一页写上文字「字<图的 seed>」。
  void recognize(EpubBookRow row) {
    final MokuroPayload payload = parseMangaJson(
      jsonOf(row).readAsStringSync(),
    );
    jsonOf(row).writeAsStringSync(
      jsonEncode(
        mangaPayloadToJson(
          MokuroPayload(
            images: <MokuroImage>[
              for (final MokuroImage image in payload.images)
                MokuroImage(
                  url: image.url,
                  size: image.size,
                  blocks: <MokuroBlock>[
                    MokuroBlock(
                      rectangle: const MokuroRect.fromLTRB(1, 1, 5, 9),
                      isVertical: true,
                      fontSize: 4,
                      zIndex: 0,
                      lines: <String>['字${image.size.width.toInt() - 8}'],
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> readAt(EpubBookRow row, int pageIndex) => db.putBookPosition(
    BookPosition(
      bookUid: row.uid,
      sectionIndex: pageIndex,
      normCharOffset: 0,
      charOffset: 0,
      updatedAt: 1234,
    ),
  );

  Future<void> forgetSignatures() =>
      db.customStatement('UPDATE source_entries SET unit_signature = NULL');

  Future<void> importedLongAgo() =>
      db.customStatement('UPDATE epub_books SET imported_at = 1000');

  test('本地散图目录中间加一页：页表更新，OCR / 进度 / 书签 / 收藏句 / 附属文件跟着页走', () async {
    page('Vol 1/001.png', 1);
    page('Vol 1/002.png', 2);
    final int sid = await addSource();
    await scan(sid);
    final EpubBookRow before = await onlyBook();
    expect(before.chapterCount, 2);
    recognize(before);
    await readAt(before, 1);
    await BookmarkRepository(db).addBookmark(
      before.uid,
      Bookmark(
        sectionIndex: 1,
        normCharOffset: 0,
        label: 'p2',
        createdAt: DateTime(2026),
      ),
    );
    await FavoriteSentenceRepository(db).add(
      FavoriteSentence(
        bookTitle: 'Vol 1',
        id: 'fav',
        text: '字2',
        bookKey: before.bookKey,
        sectionIndex: 1,
        normCharOffset: 0,
        source: kFavoriteSentenceSourceManga,
        createdAt: DateTime(2026),
      ),
    );
    File(p.join(dirOf(before), 'my_cover.jpg')).writeAsStringSync('cover');

    page('Vol 1/001b.png', 3);
    final SourceLibraryRow after = await scan(sid);

    expect(after.lastScanError, isNull);
    final EpubBookRow row = await onlyBook();
    expect(
      (row.uid, row.bookKey, row.chapterCount),
      (before.uid, before.bookKey, 3),
    );
    expect(pagesOf(row), <(String, int, String)>[
      ('001.png', 1, '字1'),
      ('001b.png', 3, ''),
      ('002.png', 2, '字2'),
    ]);
    final BookPosition position = (await db.getBookPosition(row.uid))!;
    expect((position.sectionIndex, position.updatedAt), (2, 1234));
    expect(
      (await BookmarkRepository(db).getBookmarks(row.uid)).single.sectionIndex,
      2,
    );
    expect(
      (await FavoriteSentenceRepository(db).getAll()).single.sectionIndex,
      2,
    );
    expect(
      File(p.join(dirOf(row), 'my_cover.jpg')).readAsStringSync(),
      'cover',
    );

    // 没再变：下一轮不重建。
    final DateTime written = jsonOf(row).lastModifiedSync();
    await scan(sid);
    expect(jsonOf(await onlyBook()).lastModifiedSync(), written);
  });

  test('加页后后面的文件顺次改名：OCR 按图的内容跟过去，不按文件名', () async {
    page('Vol 1/001.png', 1);
    page('Vol 1/002.png', 2);
    final int sid = await addSource();
    await scan(sid);
    recognize(await onlyBook());
    await readAt(await onlyBook(), 1);
    page('Vol 1/002.png', 3);
    page('Vol 1/003.png', 2);
    await scan(sid);
    final EpubBookRow row = await onlyBook();
    expect(pagesOf(row), <(String, int, String)>[
      ('001.png', 1, '字1'),
      ('002.png', 3, ''),
      ('003.png', 2, '字2'),
    ]);
    expect((await db.getBookPosition(row.uid))!.sectionIndex, 2);
  });

  test('升级前入库（没记过签名）的散图目录：与书里的页比，多了就更新，没多只补记', () async {
    page('Vol 1/001.png', 1);
    page('Vol 1/002.png', 2);
    page('Vol 2/001.png', 4);
    final int sid = await addSource();
    await scan(sid);
    await forgetSignatures();
    page('Vol 1/003.png', 3);
    final Map<String, EpubBookRow> before = <String, EpubBookRow>{
      for (final EpubBookRow b in await db.getAllEpubBooks()) b.title: b,
    };
    final DateTime untouched = jsonOf(before['Vol 2']!).lastModifiedSync();

    await scan(sid);

    final Map<String, EpubBookRow> after = <String, EpubBookRow>{
      for (final EpubBookRow b in await db.getAllEpubBooks()) b.title: b,
    };
    expect(after, hasLength(2));
    expect(after['Vol 1']!.uid, before['Vol 1']!.uid);
    expect(after['Vol 1']!.chapterCount, 3);
    expect(jsonOf(after['Vol 2']!).lastModifiedSync(), untouched);
    page('Vol 2/002.png', 5);
    await scan(sid);
    expect(
      (await db.getEpubBook(after['Vol 2']!.bookKey))!.chapterCount,
      2,
      reason: '补记的签名就是之后比较的基线',
    );
  });

  test('没记过签名、来源的页与书里一页都对不上：不是同一卷，书不动', () async {
    page('Vol 1/001.png', 1);
    final int sid = await addSource();
    await scan(sid);
    recognize(await onlyBook());
    await forgetSignatures();
    File(p.join(lib.path, 'Vol 1', '001.png')).deleteSync();
    page('Vol 1/a.png', 6);
    page('Vol 1/b.png', 7);
    final SourceLibraryRow after = await scan(sid);
    expect(after.lastScanError, isNull);
    expect(pagesOf(await onlyBook()), <(String, int, String)>[
      ('001.png', 1, '字1'),
    ]);
  });

  test('本地压缩包 / mokuro 清单换成多一页的版本：就地更新', () async {
    cbz('Pack.cbz', <int>[1, 2]);
    mokuro('Book', <int>[4, 5]);
    final int sid = await addSource();
    await scan(sid);
    Future<Map<String, EpubBookRow>> books() async => <String, EpubBookRow>{
      for (final EpubBookRow b in await db.getAllEpubBooks()) b.title: b,
    };
    final Map<String, EpubBookRow> before = await books();
    expect(before.keys, unorderedEquals(<String>['Pack', 'Book']));
    before.values.forEach(recognize);

    cbz('Pack.cbz', <int>[1, 2, 3]);
    mokuro('Book', <int>[4, 5, 6]);
    // 压缩包这一卷当作升级前入库的：没有签名，按文件比入库晚判。
    await db.customStatement(
      'UPDATE source_entries SET unit_signature = NULL '
      "WHERE rel_path = 'Pack.cbz'",
    );
    await importedLongAgo();
    final SourceLibraryRow scanned = await scan(sid);

    expect(scanned.lastScanError, isNull);
    final Map<String, EpubBookRow> after = await books();
    expect(after['Pack']!.uid, before['Pack']!.uid);
    expect(after['Book']!.uid, before['Book']!.uid);
    expect(
      pagesOf(after['Pack']!).map(((String, int, String) e) => e.$3),
      <String>['字1', '字2', ''],
    );
    expect(
      pagesOf(after['Book']!).map(((String, int, String) e) => e.$3),
      <String>['字4', '字5', ''],
    );
  });

  test('原件换成不是漫画的包：书留着，提示一次', () async {
    cbz('Pack.zip', <int>[1, 2]);
    final int sid = await addSource();
    await scan(sid);
    final EpubBookRow before = await onlyBook();
    final List<int> text = utf8.encode('[]');
    File(p.join(lib.path, 'Pack.zip')).writeAsBytesSync(
      ZipEncoder().encode(
        Archive()..addFile(ArchiveFile('index.json', text.length, text)),
      )!,
    );
    expect((await scan(sid)).lastScanError, contains('library copy was kept'));
    expect((await onlyBook()).uid, before.uid);
    expect(pagesOf(await onlyBook()), hasLength(2));
    expect((await scan(sid)).lastScanError, isNull);
  });

  test('远端散图目录 / 压缩包 / mokuro：变了的卷重取更新，没变的零下载', () async {
    page('Vol 1/001.png', 1);
    page('Vol 1/002.png', 2);
    // 单独一个目录：`.mokuro` 所在目录之下的页图目录都算它的图，不另成一卷。
    Directory(p.join(lib.path, 'packs')).createSync();
    cbz('packs/Pack.cbz', <int>[1, 2]);
    mokuro('Book', <int>[4, 5], dir: 'packs/');
    final _RemoteFs fs = _RemoteFs(lib);
    final int sid = await addSource(remote: true);
    await scan(sid, fs: fs);
    expect((await db.getAllEpubBooks()), hasLength(3));
    fs.downloads.clear();
    await scan(sid, fs: fs);
    expect(fs.downloads, isEmpty);

    page('Vol 1/003.png', 3);
    cbz('packs/Pack.cbz', <int>[1, 2, 3]);
    mokuro('Book', <int>[4, 5, 6], dir: 'packs/');
    expect((await scan(sid, fs: fs)).lastScanError, isNull);
    final List<EpubBookRow> after = await db.getAllEpubBooks();
    expect(after, hasLength(3));
    for (final EpubBookRow row in after) {
      expect((row.title, row.chapterCount), (row.title, 3));
      expect(pagesOf(row), hasLength(3));
    }
    fs.downloads.clear();
    await scan(sid, fs: fs);
    expect(fs.downloads, isEmpty);
  });

  test('仅索引来源：下载过的卷变了就更新，占位卷不下载', () async {
    page('Vol 1/001.png', 1);
    page('Vol 2/001.png', 2);
    final _RemoteFs fs = _RemoteFs(lib);
    final int sid = await addSource(remote: true, indexOnly: true);
    await scan(sid, fs: fs);
    Future<EpubBookRow> book(String title) async => (await db.getAllEpubBooks())
        .singleWhere((EpubBookRow b) => b.title == title);
    await SourceLibraryScanner(
      db,
      host: _Host(),
      transcribeAudiobook: null,
      requestVideoContentFullHash: () {},
    ).cacheMangaVolume(await book('Vol 1'), fs: fs);
    recognize(await book('Vol 1'));
    fs.downloads.clear();
    await scan(sid, fs: fs);
    expect(fs.downloads, isEmpty);

    page('Vol 1/002.png', 3);
    page('Vol 2/002.png', 4);
    await scan(sid, fs: fs);
    expect(fs.downloads, unorderedEquals(<String>['001.png', '002.png']));
    expect(pagesOf(await book('Vol 1')), <(String, int, String)>[
      ('001.png', 1, '字1'),
      ('002.png', 3, ''),
    ]);
    expect((await book('Vol 2')).sourceMetadata, kRemoteMangaIndexMetadata);
  });

  test('旧页在新版本里没了：落到后面最近一张还在的页', () {
    final MangaPageRelocation pages = MangaPageRelocation(
      newIndexOfOld: <int?>[0, null, 1, null],
      matches: <MangaPageMatch>[
        MangaPageMatch.same,
        MangaPageMatch.gone,
        MangaPageMatch.replaced,
        MangaPageMatch.gone,
      ],
      newPageCount: 2,
    );
    expect(
      <int>[for (int i = 0; i < 6; i++) pages.pageOf(i)],
      <int>[0, 1, 1, 1, 1, 1],
    );
  });
}
