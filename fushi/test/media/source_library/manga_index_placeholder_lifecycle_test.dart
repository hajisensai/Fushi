// 「网络漫画只建索引、首开缓存」占位行的生命周期（PR #5478 复审，BUG-6293）：
// 占位状态依附于来源——正文落位即撤、来源移除即结算；索引扫描与普通导入同一个重复判据；
// 首开判为非漫画的卷不留占位、不反复下载。

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/source_library/source_file_system.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/manga/manga_storage.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi_engine/media/source_library/book_source_condition.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

const String _root = '/remote/manga';

/// 路径 → 本地真文件的远端替身，记下每次下载的路径。
class _RemoteFs implements SourceFileSystem {
  _RemoteFs(this.files);

  final Map<String, String> files;
  final List<String> downloads = <String>[];

  /// 下载时抛错的路径。
  final Set<String> broken = <String>{};

  @override
  bool get isLocal => false;

  @override
  Future<List<SourceFileEntry>> listFiles(
    String dirPath, {
    bool recursive = false,
  }) async => <SourceFileEntry>[
    for (final String path in files.keys)
      if (path.startsWith('$dirPath/') &&
          (recursive || !path.substring(dirPath.length + 1).contains('/')))
        SourceFileEntry(
          name: p.url.basename(path),
          path: path,
          isDirectory: false,
          etag: 'etag:$path',
        ),
  ];

  @override
  Future<List<String>> listSiblingNames(String filePath) async =>
      const <String>[];

  @override
  Future<String> readText(String filePath) async =>
      File(files[filePath]!).readAsString();

  @override
  Future<String> copyToLocal(String filePath, String destDir) async {
    downloads.add(filePath);
    if (broken.contains(filePath)) throw const SocketException('offline');
    final String local = p.join(destDir, p.url.basename(filePath));
    File(local).writeAsBytesSync(File(files[filePath]!).readAsBytesSync());
    return local;
  }
}

void main() {
  late Directory tmp;
  late FushiDatabase db;
  late String page;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('manga_index_');
    EpubStorage.debugBaseDirectoryOverride = p.join(tmp.path, 'books');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    // 生产库开着外键（来源移除 = `source_id` 归空），内存库要自己打开。
    await db.customStatement('PRAGMA foreign_keys = ON');
    page = p.join(tmp.path, 'page.png');
    File(page).writeAsBytesSync(img.encodePng(img.Image(width: 8, height: 12)));
  });
  tearDown(() async {
    await db.close();
    EpubStorage.debugBaseDirectoryOverride = null;
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄释放滞后，临时目录留给系统清。
    }
  });

  SourceLibraryScanner scanner() =>
      SourceLibraryScanner(db, transcribeAudiobook: null);

  Future<int> addSource({required bool indexOnly, String root = _root}) =>
      db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Remote',
          mediaKind: 'manga',
          rootPath: root,
          transport: const Value('sftp'),
          configJson: Value(
            indexOnly ? configWithMangaIndex(null, true) : null,
          ),
          createdAt: 1,
        ),
      );

  Future<SourceLibraryRow> scan(int id, _RemoteFs fs) async {
    await scanner().scan((await db.getMediaSourceById(id))!, fs: fs);
    final SourceLibraryRow after = (await db.getMediaSourceById(id))!;
    return after;
  }

  Future<EpubBookRow> onlyBook() async => (await db.getAllEpubBooks()).single;

  Future<List<String>> titles() async =>
      <String>[for (final EpubBookRow b in await db.getAllEpubBooks()) b.title]
        ..sort();

  String dirOf(EpubBookRow row) =>
      rootRegistry.localPathOrEmpty(row.extractDir);

  bool cached(EpubBookRow row) =>
      File(p.join(dirOf(row), row.epubPath)).existsSync();

  void loseContent(EpubBookRow row) =>
      Directory(dirOf(row)).deleteSync(recursive: true);

  /// 根目录下一卷页图目录。
  _RemoteFs volumeFs([String title = 'Vol 1']) =>
      _RemoteFs(<String, String>{'$_root/$title/001.png': page});

  Future<String> importByHand(String title) async {
    final Directory dir = Directory(p.join(tmp.path, 'hand', title))
      ..createSync(recursive: true);
    File(page).copySync(p.join(dir.path, '001.png'));
    return MangaImporter.importFromImageFolder(
      db: db,
      imageDirPath: dir.path,
      title: title,
      policy: const DuplicatePolicy.skip(),
    );
  }

  /// 打上标签 = 用户数据。
  Future<void> tag(EpubBookRow row) async =>
      db.addTagToBook(row.bookKey, await db.createTag('keep', 0));

  group('移除来源', () {
    for (final bool indexOnly in <bool>[false, true]) {
      test('没碰过的占位行一起删掉，${indexOnly ? '索引' : '普通'}模式重新添加照常入库', () async {
        final _RemoteFs fs = volumeFs();
        final int first = await addSource(indexOnly: true);
        await scan(first, fs);
        expect((await onlyBook()).sourceMetadata, kRemoteMangaIndexMetadata);
        await db.deleteMediaSource(first);
        expect(await db.getAllEpubBooks(), isEmpty);

        final int again = await addSource(indexOnly: indexOnly);
        await scan(again, fs);
        final EpubBookRow row = await onlyBook();
        expect((row.title, row.sourceId), ('Vol 1', again));
        await scanner().cacheMangaVolume(row, fs: fs);
        expect(cached(await onlyBook()), isTrue);
      });

      test('带用户数据的占位行变回内容缺失行，${indexOnly ? '索引' : '普通'}'
          '模式重新添加恢复到同一行', () async {
        final _RemoteFs fs = volumeFs();
        final int first = await addSource(indexOnly: true);
        await scan(first, fs);
        final EpubBookRow before = await onlyBook();
        await tag(before);
        await db.deleteMediaSource(first);
        final EpubBookRow kept = await onlyBook();
        expect(kept.uid, before.uid);
        expect(kept.sourceMetadata, isNull);

        final int again = await addSource(indexOnly: indexOnly);
        await scan(again, fs);
        await scanner().cacheMangaVolume(await onlyBook(), fs: fs);
        final EpubBookRow restored = await onlyBook();
        expect(restored.uid, before.uid);
        expect(restored.chapterCount, 1);
        expect(cached(restored), isTrue);
        expect(await db.getTagsForBook(restored.bookKey), hasLength(1));
      });
    }

    test('带用户数据的占位行可由手动导入同名卷恢复', () async {
      final int sid = await addSource(indexOnly: true);
      await scan(sid, volumeFs());
      final EpubBookRow before = await onlyBook();
      await tag(before);
      await db.deleteMediaSource(sid);
      await importByHand('Vol 1');
      final EpubBookRow after = await onlyBook();
      expect(after.uid, before.uid);
      expect(cached(after), isTrue);
    });

    test('用户合集里的占位行保留，规则自动归的组不算用户数据', () async {
      final int sid = await addSource(indexOnly: true);
      await scan(
        sid,
        _RemoteFs(<String, String>{
          '$_root/Saga 1/001.png': page,
          '$_root/Saga 2/001.png': page,
          '$_root/Solo/001.png': page,
        }),
      );
      final EpubBookRow solo = (await db.getAllEpubBooks()).singleWhere(
        (EpubBookRow b) => b.title == 'Solo',
      );
      expect(
        <String>[
          for (final MediaCollectionRow c in await db.getAllMediaCollections())
            c.origin,
        ],
        <String>[CollectionOrigin.rule.dbValue],
        reason: 'Saga 1 / 2 由规则归组器自动归成一组',
      );
      final int mine = await db.createMediaCollection('mine');
      await db.addToCollection(mine, MediaKind.epub, solo.uid);
      await db.deleteMediaSource(sid);
      expect(await titles(), <String>['Solo']);
    });

    test('已缓存的卷是普通漫画行：来源移除后内容丢了，重新导入仍恢复到原条目', () async {
      final _RemoteFs fs = volumeFs();
      final int sid = await addSource(indexOnly: true);
      await scan(sid, fs);
      await scanner().cacheMangaVolume(await onlyBook(), fs: fs);
      final EpubBookRow before = await onlyBook();
      expect(before.sourceMetadata, isNull);
      await db.deleteMediaSource(sid);
      expect((await onlyBook()).uid, before.uid, reason: '下载过的卷随来源移除保留');
      loseContent(before);
      await importByHand('Vol 1');
      final EpubBookRow after = await onlyBook();
      expect(after.uid, before.uid);
      expect(cached(after), isTrue);
    });
  });

  test('「仅索引」来源里已缓存的卷内容又丢了：不报不可用，再次打开重新取', () async {
    final _RemoteFs fs = volumeFs();
    final int sid = await addSource(indexOnly: true);
    await scan(sid, fs);
    await scanner().cacheMangaVolume(await onlyBook(), fs: fs);
    final EpubBookRow row = await onlyBook();
    loseContent(row);
    await scan(sid, fs);
    expect(await loadBookSourceConditions(db), isEmpty);
    await scanner().cacheMangaVolume(row, fs: fs);
    expect(cached(await onlyBook()), isTrue);
    expect(fs.downloads, hasLength(2));

    // 原件不在来源里了：打开也取不回来，照常报。
    loseContent(row);
    await scan(sid, _RemoteFs(<String, String>{'$_root/Vol 9/001.png': page}));
    expect(
      (await loadBookSourceConditions(db))[row.bookKey]?.unavailable,
      BookUnavailableReason.originalMissing,
    );
  });

  group('索引扫描与普通导入同一个重复判据', () {
    test('与手动导入的书同名：不建占位', () async {
      await importByHand('Vol 1');
      await scan(await addSource(indexOnly: true), volumeFs());
      expect(await titles(), <String>['Vol 1']);
      expect((await onlyBook()).sourceId, isNull);
    });

    test('与别的来源的书同名：不建占位、不抢归属', () async {
      final int other = await addSource(indexOnly: false, root: '/other');
      await scan(
        other,
        _RemoteFs(<String, String>{'/other/Vol 1/001.png': page}),
      );
      await scan(await addSource(indexOnly: true), volumeFs());
      expect(await titles(), <String>['Vol 1']);
      expect((await onlyBook()).sourceId, other);
    });

    test('来源移除后保留的书：重新以仅索引添加不多出一份', () async {
      final int first = await addSource(indexOnly: false);
      await scan(first, volumeFs());
      await db.deleteMediaSource(first);
      await scan(await addSource(indexOnly: true), volumeFs());
      expect(await titles(), <String>['Vol 1']);
    });

    test('本来源没登记过的旧行：认领它，之后不再动', () async {
      final _RemoteFs fs = volumeFs();
      final int sid = await addSource(indexOnly: true);
      await scan(sid, fs);
      final EpubBookRow before = await onlyBook();
      // 插行后、索引落盘前进程被杀。
      await db.delete(db.sourceEntries).go();
      await scan(sid, fs);
      expect((await onlyBook()).uid, before.uid);
      await scanner().cacheMangaVolume(await onlyBook(), fs: fs);
      expect(cached(await onlyBook()), isTrue);
    });

    test('本来源两个在场文件同名：仍是两卷', () async {
      await scan(
        await addSource(indexOnly: true),
        _RemoteFs(<String, String>{
          '$_root/A/Vol 1.cbz': page,
          '$_root/B/Vol 1.cbz': page,
        }),
      );
      expect(await titles(), <String>['Vol 1', 'Vol 1 (2)']);
    });
  });

  test('首开判为非漫画：说明原因、删掉占位、落盘结论，之后不再下载', () async {
    final Archive archive = Archive()
      ..addFile(ArchiveFile('readme.txt', 5, utf8.encode('hello')));
    final String zip = p.join(tmp.path, 'notes.zip');
    File(zip).writeAsBytesSync(ZipEncoder().encode(archive)!);
    final _RemoteFs fs = _RemoteFs(<String, String>{'$_root/notes.zip': zip});
    final int sid = await addSource(indexOnly: true);
    await scan(sid, fs);
    final EpubBookRow row = await onlyBook();
    await expectLater(
      scanner().cacheMangaVolume(row, fs: fs),
      throwsA(
        isA<MangaImportException>().having(
          (MangaImportException e) => '$e',
          'message',
          contains('not a manga volume'),
        ),
      ),
    );
    expect(fs.downloads, hasLength(1));
    expect(await db.getAllEpubBooks(), isEmpty);
    await scan(sid, fs);
    expect(await db.getAllEpubBooks(), isEmpty);
    // 切回整卷导入也认这条结论。
    await db.updateMediaSourceConfigJson(
      sid,
      configWithMangaIndex(null, false),
    );
    expect((await scan(sid, fs)).lastScanError, isNull);
    expect(fs.downloads, hasLength(1));
  });

  test('首开失败（断网）保留占位，之后还能再打开', () async {
    final _RemoteFs fs = volumeFs()..broken.add('$_root/Vol 1/001.png');
    await scan(await addSource(indexOnly: true), fs);
    final EpubBookRow row = await onlyBook();
    await expectLater(
      scanner().cacheMangaVolume(row, fs: fs),
      throwsA(isA<SocketException>()),
    );
    fs.broken.clear();
    await scanner().cacheMangaVolume(await onlyBook(), fs: fs);
    expect((await onlyBook()).uid, row.uid);
    expect(cached(await onlyBook()), isTrue);
  });

  test('切回整卷导入时有分卷没下成：旧合订本不被占位卷取代', () async {
    final _RemoteFs fs = _RemoteFs(<String, String>{
      '$_root/Saga/Vol 1/001.png': page,
      '$_root/Saga/Vol 2/001.png': page,
    });
    // 旧版把整个系列目录导成的合订本。
    await importByHand('Saga');
    final int sid = await addSource(indexOnly: true);
    await (db.update(
      db.epubBooks,
    )).write(EpubBooksCompanion(sourceId: Value<int?>(sid)));
    await scan(sid, fs);
    expect(await titles(), <String>['Saga', 'Saga Vol 1', 'Saga Vol 2']);
    await db.updateMediaSourceConfigJson(
      sid,
      configWithMangaIndex(null, false),
    );
    fs.broken.add('$_root/Saga/Vol 2/001.png');
    await scan(sid, fs);
    expect(await titles(), contains('Saga'));
    fs.broken.clear();
    await scan(sid, fs);
    expect(await titles(), <String>['Saga Vol 1', 'Saga Vol 2']);
  });
}
