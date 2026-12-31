/// Kindle 书（mobi / azw3）是 EPUB 的另一种容器（拍板台 yZdGa-U330）：从各入口进来都落成与
/// EPUB 同构的书 / 漫画，有加密的说清楚原因。样本为自造内容，见
/// `native/fushi_compute/testdata/kindle/README.md`。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/import/import_flow_mixin.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/ctl_library_import.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/epub/epub_container.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_parser.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/manga/manga_archive_importer.dart';
import 'package:fushi_engine/media/manga/manga_archive_probe.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:path/path.dart' as p;

String _sample(String name) => p.normalize(
  p.absolute('..', 'native', 'fushi_compute', 'testdata', 'kindle', name),
);

/// 把样本第一条记录头里的加密方式改成 2（Mobipocket DRM）。
Uint8List _encrypted(String name) {
  final Uint8List bytes = File(_sample(name)).readAsBytesSync();
  final int record0 = ByteData.sublistView(bytes).getUint32(78);
  bytes[record0 + 13] = 2;
  return bytes;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late FushiDatabase db;

  setUp(() {
    root = Directory.systemTemp.createTempSync('fushi_kindle_');
    EpubStorage.debugBaseDirectoryOverride = p.join(root.path, 'app');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    EpubStorage.debugBaseDirectoryOverride = null;
    root.deleteSync(recursive: true);
  });

  String copyAs(String sample, String name) =>
      File(_sample(sample)).copySync(p.join(root.path, name)).path;

  LibraryCtlImporter importer() => LibraryCtlImporter(
    db: db,
    folderTranscribeAudiobook: null,
    galgameRepo: GalgameRepository(db),
    isKindEnabled: (LibraryCtlKind _) => true,
    keepDuplicates: false,
  );

  for (final String name in <String>[
    'novel_kf7.mobi',
    'novel_joint.mobi',
    'novel_kf8.azw3',
  ]) {
    test('$name 导成文字书：书名、章节、封面、目录都在', () async {
      final String path = p.join(root.path, name);
      File(_sample(name)).copySync(path);
      final LibraryCtlImportResult result = (await importer().importAll(
        <String>[path],
      )).single;
      expect(
        result.status,
        LibraryCtlImportStatus.imported,
        reason: result.message,
      );
      final EpubBookRow row = (await db.getAllEpubBooks()).single;
      expect(row.format, BookFormat.epub.dbValue);
      expect(row.title, '試験の本');
      expect(row.author, '作者名');
      expect(row.coverPath, isNotNull);
      final EpubBook book = EpubParser.parseFromExtracted(
        rootRegistry.localPathOrEmpty(row.extractDir),
      );
      expect(book.chapters.length, greaterThanOrEqualTo(3));
      expect(book.toc.map((EpubTocItem e) => e.label), <String>[
        '第一章',
        '第二章',
        // calibre 写 KF7 时把目录拍平了：小节与章同级。
        if (name.contains('kf7')) '節',
      ]);
    });
  }

  for (final String name in <String>[
    'comic_kf7.mobi',
    'comic_joint.mobi',
    'comic_kf8.azw3',
  ]) {
    test('$name 认成漫画，五页都在', () async {
      expect(
        await looksLikeImageArchiveInBackground(_sample(name), db: db),
        isTrue,
      );
      final List<(int, int)> progress = <(int, int)>[];
      final String key = await MangaArchiveImporter.importArchive(
        db: db,
        archivePath: _sample(name),
        onProgress: (int done, int total) => progress.add((done, total)),
      );
      final EpubBookRow row = (await db.getEpubBook(key))!;
      expect(row.format, BookFormat.manga.dbValue);
      final List<String> pages = <String>[
        for (final FileSystemEntity e in Directory(
          p.join(root.path, 'app'),
        ).listSync(recursive: true))
          if (e is File && p.extension(e.path) == '.png' ||
              e is File && p.extension(e.path) == '.jpg')
            p.basename(e.path),
      ];
      expect(
        pages.where((String n) => n.startsWith('page_')),
        hasLength(5),
        reason: '$pages',
      );
      expect(progress.last.$1, progress.last.$2);
    });
  }

  test('文字书不认成漫画；漫画导入在落盘之前否决', () async {
    expect(
      await looksLikeImageArchiveInBackground(_sample('novel_kf8.azw3')),
      isFalse,
    );
    await expectLater(
      MangaArchiveImporter.importArchive(
        db: db,
        archivePath: _sample('novel_kf8.azw3'),
      ),
      throwsA(isA<MangaArchiveNotMangaException>()),
    );
    expect(await db.getAllEpubBooks(), isEmpty);
  });

  test('容器种类由内容决定：互联推来的临时名是 .epub 也照样导入', () async {
    final String path = copyAs('novel_joint.mobi', 'upload.epub');
    expect(epubContainerKindSync(path), EpubContainerKind.kindle);
    expect(EpubParser.readTitleSync(path), '試験の本');
    expect(EpubParser.readLanguageSync(path), 'ja');
    await EpubImporter.importFromPath(
      db: db,
      filePath: path,
      fileName: 'upload.epub',
    );
    expect((await db.getAllEpubBooks()).single.title, '試験の本');

    final String zip = p.join(root.path, 'really.azw3');
    File(zip).writeAsBytesSync(<int>[0x50, 0x4B, 3, 4, ...List.filled(80, 0)]);
    expect(epubContainerKindSync(zip), EpubContainerKind.zip);

    // Palm 库名（文件开头）取自书名，以 PK 开头的不是 zip。
    final Uint8List titled = File(_sample('novel_joint.mobi')).readAsBytesSync()
      ..setAll(0, <int>[0x50, 0x4B, 0x20]);
    final String named = p.join(root.path, 'pk.mobi');
    File(named).writeAsBytesSync(titled);
    expect(epubContainerKindSync(named), EpubContainerKind.kindle);
    expect(EpubParser.readTitleSync(named), '試験の本');
  });

  test('漫画定性探测与导入一样按展开预算封顶', () {
    expect(
      MangaArchiveImporter.imageEpubRejection(_sample('comic_kf8.azw3')),
      isNull,
    );
    expect(
      MangaArchiveImporter.imageEpubRejection(
        _sample('comic_kf8.azw3'),
        limits: const MangaArchiveExtractionLimits(maxTotalBytes: 1024),
      ),
      contains('expands beyond'),
    );
  });

  test('有加密：不落任何行，文案说清楚是加密', () async {
    final String path = p.join(root.path, 'drm.azw3');
    File(path).writeAsBytesSync(_encrypted('novel_kf8.azw3'));
    Object? error;
    try {
      await EpubImporter.importFromPath(
        db: db,
        filePath: path,
        fileName: 'drm.azw3',
      );
    } on Exception catch (e) {
      error = e;
    }
    expect(error, isA<KindleBookRejectedException>());
    expect(importFailureMessage(error!), t.book_import_kindle_encrypted);
    expect(
      (await kindleBookRejection(path))?.rejection,
      KindleBookRejection.encrypted,
    );
    expect(kindleBookRejectionSync(_sample('novel_kf8.azw3')), isNull);
    expect(await db.getAllEpubBooks(), isEmpty);
    expect(
      (await importer().importAll(<String>[path])).single.message,
      contains('encrypted'),
    );
  });

  test('坏文件与 EPUB 同一种报法；清掉写了一半的目录', () {
    final String path = p.join(root.path, 'cut.mobi');
    final Uint8List whole = File(_sample('novel_kf8.azw3')).readAsBytesSync();
    File(path).writeAsBytesSync(whole.sublist(0, 900));
    final String out = p.join(root.path, 'out');
    expect(
      () => EpubParser.parseSyncFromPath(path, out),
      throwsA(isA<EpubArchiveCorruptException>()),
    );
    expect(Directory(out).existsSync(), isFalse);
  });

  test('解出总量受同一个上限约束，两段共用', () {
    final ZipExtractionCap cap = ZipExtractionCap(
      maxTotalBytes: 12 * 1024,
      maxEntryBytes: 1 << 20,
    );
    final EpubStagedExtraction staged = EpubParser.openStagedFromPath(
      _sample('comic_kf8.azw3'),
      p.join(root.path, 'out'),
      cap: cap,
      deferEntry: (String name) => name.endsWith('.png'),
    );
    expect(cap.expandedBytes, greaterThan(0));
    cap.addExpanded(cap.remainingBytes - 10);
    expect(staged.extractDeferred, throwsA(isA<ZipExtractionLimitException>()));
    staged.close();
  });
}
