// 反馈 XuYRmdvJOi：用户从库里移除、文件还留在来源文件夹的条目，重扫不再加回来；来源页恢复
// 之后才回来。书、漫画、有声书、视频、游戏走同一套记录与同一个扫描入口。
//
// 每个种类：扫进来 → 用户删 → 重扫不回来 → 恢复 → 重扫回来。另外钉住：不是用户删的
// （对账回收、内部删行）绝不记；文件挪位置 / 改名认得出；同一位置后来换成别的文件照常导入；
// 自己重新导入清掉标记；重叠来源一起记；连文件一起删不记。来源没有认领权的（手动导入的、
// 同来源的另一份、别的来源的那本）删了同样不回来。
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/video/video_library_delete.dart';
import 'package:fushi/src/mining/galgame_library.dart';
import 'package:fushi/src/mining/galgame_repository.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi_engine/media/source_library/source_dismissals.dart';
import 'package:fushi_engine/media/source_library/source_entry_store.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

void _writeEpub(String path, String title, {String body = 'Hello world.'}) {
  final Archive archive = Archive();
  void add(String name, String text) {
    final List<int> bytes = Uint8List.fromList(text.codeUnits);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add(
    'META-INF/container.xml',
    '<?xml version="1.0"?><container version="1.0" '
        'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>'
        '<rootfile full-path="OEBPS/content.opf" '
        'media-type="application/oebps-package+xml"/></rootfiles></container>',
  );
  add(
    'OEBPS/content.opf',
    '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" '
        'version="3.0" unique-identifier="id"><metadata '
        'xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>$title</dc:title>'
        '</metadata><manifest><item id="c" href="c.xhtml" '
        'media-type="application/xhtml+xml"/></manifest>'
        '<spine><itemref idref="c"/></spine></package>',
  );
  add(
    'OEBPS/c.xhtml',
    '<?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml"><head>'
        '<title>C</title></head><body><p>$body</p></body></html>',
  );
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive)!);
}

void _writePage(String path) => File(path)
  ..parent.createSync(recursive: true)
  ..writeAsBytesSync(img.encodePng(img.Image(width: 20, height: 40)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late Directory library;
  late FushiDatabase db;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_dismissals_');
    library = Directory(p.join(tmp.path, 'library'))..createSync();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (MethodCall call) async => switch (call.method) {
            'getApplicationDocumentsDirectory' => p.join(tmp.path, 'documents'),
            'getTemporaryDirectory' => p.join(tmp.path, 'systemp'),
            'getApplicationSupportDirectory' => p.join(tmp.path, 'support'),
            _ => null,
          },
        );
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(
        setup: (dynamic raw) => raw.execute('PRAGMA foreign_keys = ON'),
      ),
    );
  });

  tearDown(() async {
    await db.close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    AppPaths.debugResetDocumentsLayoutCache();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<int> addSource(SourceLibraryKind kind, {String? root}) =>
      db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: kind.dbValue,
          mediaKind: kind.dbValue,
          rootPath: root ?? library.path,
          recursive: const Value<bool>(true),
          createdAt: 1,
        ),
      );

  Future<int> scan(int sourceId) async {
    final SourceLibraryRow source = (await db.getMediaSourceById(sourceId))!;
    final summary = await SourceLibraryScanner(
      db,
      transcribeAudiobook: null,
    ).scan(source);
    expect(summary.error, isNull);
    return summary.importedMediaCount;
  }

  String at(String rel) => p.joinAll(<String>[library.path, ...rel.split('/')]);

  Future<List<String>> removed(int sourceId) async => <String>[
    for (final RemovedSourceItem i in await removedSourceItems(db, sourceId))
      i.title,
  ];

  Future<void> restoreAll(int sourceId) async {
    for (final RemovedSourceItem i in await removedSourceItems(db, sourceId)) {
      await db.restoreDismissedSourceEntries(sourceId, i.relPaths);
    }
  }

  Future<void> userDeletesBook() async => db.deleteEpubBook(
    (await db.getAllEpubBooks()).single.bookKey,
    tombstone: true,
  );

  Future<void> userDeletesVideos(Iterable<String> uids) =>
      VideoBookRepository(db).deleteVideoBooks(uids, dismissFromSources: true);

  test('书：删了不回来，恢复后回来', () async {
    _writeEpub(at('a.epub'), 'Alpha');
    final int source = await addSource(SourceLibraryKind.book);
    expect(await scan(source), 1);
    await userDeletesBook();
    expect(await scan(source), 0);
    expect(await scan(source), 0, reason: '第二轮扫描也不能把标记冲掉');
    expect(await db.getAllEpubBooks(), isEmpty);
    expect(await removed(source), <String>['a']);
    expect(await db.countMediaBySourceId(source, SourceLibraryKind.book), 0);

    await restoreAll(source);
    expect(await scan(source), 1);
    expect((await db.getAllEpubBooks()).single.title, 'Alpha');
    expect(await removed(source), isEmpty);
  });

  test('漫画（散图目录与压缩包）：删了不回来，恢复后回来', () async {
    _writePage(at('Vol.1/001.png'));
    _writePage(at('Vol.1/002.png'));
    final int source = await addSource(SourceLibraryKind.manga);
    expect(await scan(source), 1);
    await userDeletesBook();
    expect(await scan(source), 0);
    expect(await removed(source), <String>['Vol.1']);
    await restoreAll(source);
    expect(await scan(source), 1);
  });

  test('有声书：删了不回来，恢复后回来', () async {
    _writeEpub(at('Book/book.epub'), 'Listen');
    File(at('Book/01.mp3')).writeAsBytesSync(List<int>.filled(16, 0));
    File(
      at('Book/book.srt'),
    ).writeAsStringSync('1\n00:00:00,000 --> 00:00:02,000\nHello world.\n\n');
    final int source = await addSource(SourceLibraryKind.audiobook);
    await scan(source);
    final int imported = (await db.getAllEpubBooks()).length;
    expect(imported, 1);
    await userDeletesBook();
    await scan(source);
    expect(await db.getAllEpubBooks(), isEmpty);
    expect(await removed(source), hasLength(1));
    await restoreAll(source);
    await scan(source);
    expect(await db.getAllEpubBooks(), hasLength(1));
  });

  test('视频：删了不回来，没删的照旧，恢复后回来', () async {
    File(at('a.mp4')).writeAsBytesSync(<int>[1]);
    File(at('b.mp4')).writeAsBytesSync(<int>[2, 2]);
    final int source = await addSource(SourceLibraryKind.video);
    expect(await scan(source), 2);
    final VideoBookRow a = (await db.allVideoBooks()).firstWhere(
      (VideoBookRow r) =>
          rootRegistry.localPathOrEmpty(r.videoPath).endsWith('a.mp4'),
    );
    await userDeletesVideos(<String>[a.bookUid]);
    expect(await scan(source), 0);
    expect(await db.allVideoBooks(), hasLength(1));
    expect(await removed(source), <String>['a']);
    await restoreAll(source);
    expect(await scan(source), 1);
    expect(await db.allVideoBooks(), hasLength(2));
  });

  test('视频：清单里列着的已移除文件不借清单回来', () async {
    File(at('ep1.mp4')).writeAsBytesSync(<int>[1]);
    File(at('ep2.mp4')).writeAsBytesSync(<int>[2, 2]);
    File(at('show.m3u8')).writeAsStringSync(
      '#EXTM3U\n#EXTINF:-1,One\nep1.mp4\n#EXTINF:-1,Two\nep2.mp4\n',
    );
    final int source = await addSource(SourceLibraryKind.video);
    await scan(source);
    final VideoBookRow one = (await db.allVideoBooks()).firstWhere(
      (VideoBookRow r) =>
          rootRegistry.localPathOrEmpty(r.videoPath).endsWith('ep1.mp4'),
    );
    await userDeletesVideos(<String>[one.bookUid]);
    await scan(source);
    expect(<String>[
      for (final VideoBookRow r in await db.allVideoBooks())
        p.basename(rootRegistry.localPathOrEmpty(r.videoPath)),
    ], isNot(contains('ep1.mp4')));
    expect(await removed(source), <String>['ep1']);
  });

  test('游戏：删了不回来，自己重新添加后标记清掉', () async {
    final String exe = at('ATRI/atri.exe');
    File(exe)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(<int>[0]);
    final int source = await addSource(SourceLibraryKind.game);
    await scan(source);
    final GalgameRow game = (await db.getAllGalgames()).single;
    final GalgameRepository repo = GalgameRepository(db);
    await repo.remove(game.id);
    await scan(source);
    expect(await db.getAllGalgames(), isEmpty);
    expect(await removed(source), <String>['ATRI']);

    // 自己把 exe 加回来：不是恢复按钮，但同样算「要它」。
    await db.upsertGalgames(<GalgamesCompanion>[game.toCompanion(false)]);
    expect(await removed(source), isEmpty);
    await scan(source);
    expect(await db.getAllGalgames(), hasLength(1));

    // 再删一次照样记得住。
    await db.deleteGalgame(game.id, dismissFromSources: true);
    await scan(source);
    expect(await db.getAllGalgames(), isEmpty);
  });

  test('不是用户删的不记：内部删行后重扫照常回来', () async {
    _writeEpub(at('a.epub'), 'Alpha');
    final int books = await addSource(SourceLibraryKind.book);
    await scan(books);
    await db.deleteEpubBook((await db.getAllEpubBooks()).single.bookKey);
    expect(await removed(books), isEmpty);
    expect(await scan(books), 1);

    File(at('v.mp4')).writeAsBytesSync(<int>[1]);
    final int videos = await addSource(SourceLibraryKind.video);
    await scan(videos);
    await VideoBookRepository(
      db,
    ).deleteVideoBooks(<String>[(await db.allVideoBooks()).single.bookUid]);
    expect(await removed(videos), isEmpty);
    expect(await scan(videos), 1);
  });

  test('只读元数据的整表对账把失效条目回收，不算用户移除', () async {
    File(at('v.mp4')).writeAsBytesSync(<int>[1]);
    File(at('keep1.mp4')).writeAsBytesSync(<int>[1, 1]);
    File(at('keep2.mp4')).writeAsBytesSync(<int>[1, 1, 1]);
    final int source = await addSource(SourceLibraryKind.video);
    await scan(source);
    final File moved = File(at('v.mp4')).renameSync(p.join(tmp.path, 'v.mp4'));
    await scan(source);
    expect(await db.dismissedSourceEntries(source), isEmpty);
    moved.renameSync(at('v.mp4'));
    await scan(source);
    expect(await db.allVideoBooks(), hasLength(3));
  });

  test('挪了位置或改了名的同一个文件仍算已移除', () async {
    _writeEpub(at('a.epub'), 'Alpha');
    final int source = await addSource(SourceLibraryKind.book);
    await scan(source);
    await userDeletesBook();
    Directory(at('sub')).createSync();
    File(at('a.epub')).renameSync(at('sub/renamed.epub'));
    expect(await scan(source), 0);
    final List<RemovedSourceItem> items = await removedSourceItems(db, source);
    expect(items.single.relPaths, <String>['sub/renamed.epub']);
    await restoreAll(source);
    expect(await scan(source), 1);
  });

  test('文件消失过、同一位置又放进另一个文件：照常导入', () async {
    _writeEpub(at('a.epub'), 'Alpha');
    final int source = await addSource(SourceLibraryKind.book);
    await scan(source);
    await userDeletesBook();
    File(at('a.epub')).deleteSync();
    await scan(source);
    expect(await removed(source), isEmpty, reason: '没有文件可恢复，不列');
    expect(
      await db.dismissedSourceEntries(source),
      hasLength(1),
      reason: '盘可能只是没挂上，标记留着',
    );
    _writeEpub(at('a.epub'), 'Beta', body: 'Another, longer book entirely.');
    expect(await scan(source), 1);
    expect((await db.getAllEpubBooks()).single.title, 'Beta');
  });

  test('盘没挂上又挂回来的同一个文件：仍算已移除', () async {
    _writeEpub(at('a.epub'), 'Alpha');
    _writeEpub(at('b.epub'), 'Beta');
    final int source = await addSource(SourceLibraryKind.book);
    await scan(source);
    await db.deleteEpubBook('Alpha', tombstone: true);
    final File away = File(at('a.epub')).renameSync(p.join(tmp.path, 'a.epub'));
    await scan(source);
    away.renameSync(at('a.epub'));
    expect(await scan(source), 0);
    expect(await removed(source), <String>['a']);
  });

  test('自己重新导入来源里的这本：标记改回认领，下次扫描不动它', () async {
    _writeEpub(at('a.epub'), 'Alpha');
    final int source = await addSource(SourceLibraryKind.book);
    await scan(source);
    await userDeletesBook();
    await EpubImporter.importFromFile(db: db, filePath: at('a.epub'));
    expect(await db.dismissedSourceEntries(source), isEmpty);
    expect(await scan(source), 0);
    expect(await db.getAllEpubBooks(), hasLength(1));
  });

  test('重叠的同类来源一起记、一起恢复', () async {
    File(at('sub/v.mp4'))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(<int>[1]);
    final int outer = await addSource(SourceLibraryKind.video);
    final int inner = await addSource(SourceLibraryKind.video, root: at('sub'));
    await scan(outer);
    await scan(inner);
    await userDeletesVideos(<String>[
      for (final VideoBookRow r in await db.allVideoBooks()) r.bookUid,
    ]);
    await scan(inner);
    await scan(outer);
    expect(await db.allVideoBooks(), isEmpty);
    await restoreAll(inner);
    expect(await removed(outer), isEmpty);
    await scan(outer);
    expect(await db.allVideoBooks(), hasLength(1));
  });

  test('视频删除弹窗：只删条目才记，连本地文件一起删不记', () async {
    File(at('a.mp4')).writeAsBytesSync(<int>[1]);
    File(at('b.mp4')).writeAsBytesSync(<int>[2, 2]);
    final int source = await addSource(SourceLibraryKind.video);
    await scan(source);
    final VideoBookRepository repo = VideoBookRepository(db);
    final Map<String, VideoBookRow> rows = <String, VideoBookRow>{
      for (final VideoBookRow r in await db.allVideoBooks())
        p.basename(rootRegistry.localPathOrEmpty(r.videoPath)): r,
    };
    await deleteVideoBooksWithDecision(
      repo: repo,
      database: db,
      pipeline: null,
      bookUids: <String>[rows['a.mp4']!.bookUid],
      decision: const DeleteDecision(
        scope: DeleteScope.keepLocalOnly,
        deleteLocalFiles: true,
      ),
    );
    expect(await db.dismissedSourceEntries(source), isEmpty);
    await deleteVideoBooksWithDecision(
      repo: repo,
      database: db,
      pipeline: null,
      bookUids: <String>[rows['b.mp4']!.bookUid],
      decision: const DeleteDecision(
        scope: DeleteScope.keepLocalOnly,
        deleteLocalFiles: false,
      ),
    );
    expect(await removed(source), <String>['b']);
  });

  test('来源删掉，标记随之消失', () async {
    _writeEpub(at('a.epub'), 'Alpha');
    final int source = await addSource(SourceLibraryKind.book);
    await scan(source);
    await userDeletesBook();
    await db.deleteMediaSource(source);
    expect(await db.select(db.sourceEntries).get(), isEmpty);
  });

  test('扫描途中删掉的条目不被工作集的旧认领盖回去', () async {
    final int source = await addSource(SourceLibraryKind.book);
    final SourceEntryIndex index = await SourceEntryIndex.load(
      db,
      source,
      SourceLibraryKind.book,
    );
    await db
        .into(db.sourceEntries)
        .insert(
          SourceEntriesCompanion.insert(
            sourceId: source,
            relPath: 'a.epub',
            entryRole: SourceEntryRole.dismissed.dbValue,
            mediaType: SourceLibraryKind.book.dbValue,
            mediaUid: const Value<String?>('gone'),
          ),
        );
    index.put('a.epub', 'gone');
    await index.save(db, seen: <String>{'a.epub'});
    expect(await db.dismissedSourceEntries(source), hasLength(1));
  });

  group('来源没有认领权的同一条', () {
    Future<List<String>> titles() async => <String>[
      for (final EpubBookRow r in await db.getAllEpubBooks()) r.title,
    ];

    Future<List<String>> rolesOf(int sourceId) async => <String>[
      for (final SourceEntryRow r in await SourceEntryStore(
        db,
      ).entriesOf(sourceId))
        '${r.relPath}:${r.entryRole}',
    ]..sort();

    test('书：先手动导入、扫描判重跳过，再删', () async {
      _writeEpub(at('a.epub'), 'Alpha');
      await EpubImporter.importFromFile(db: db, filePath: at('a.epub'));
      final int source = await addSource(SourceLibraryKind.book);
      expect(await scan(source), 0);
      expect(await rolesOf(source), <String>['a.epub:duplicate']);
      expect(
        await db.countMediaBySourceId(source, SourceLibraryKind.book),
        0,
        reason: '只是事实，不算本来源的书',
      );
      await userDeletesBook();
      expect(await scan(source), 0);
      expect(await scan(source), 0);
      expect(await titles(), isEmpty);
      expect(await removed(source), <String>['a']);
      await restoreAll(source);
      expect(await scan(source), 1);
      expect(await titles(), <String>['Alpha']);
    });

    test('书：手动导入后没扫描就删', () async {
      _writeEpub(at('a.epub'), 'Alpha');
      final int source = await addSource(SourceLibraryKind.book);
      await EpubImporter.importFromFile(db: db, filePath: at('a.epub'));
      await userDeletesBook();
      expect(await scan(source), 0);
      expect(await removed(source), <String>['a']);
      await restoreAll(source);
      expect(await scan(source), 1);
    });

    test('书：同一来源里两份副本', () async {
      _writeEpub(at('books/a.epub'), 'Alpha');
      _writeEpub(at('books/copy.epub'), 'Alpha', body: 'Second copy.');
      final int source = await addSource(SourceLibraryKind.book);
      expect(await scan(source), 1);
      await userDeletesBook();
      expect(await scan(source), 0);
      final RemovedSourceItem item = (await removedSourceItems(
        db,
        source,
      )).single;
      expect(item.relPaths, <String>['books/a.epub', 'books/copy.epub']);
      expect(item.title, 'a', reason: '书按文件名显示，不拿所在目录当书名');
      await restoreAll(source);
      expect(await scan(source), 1);
      expect(await titles(), <String>['Alpha']);
    });

    test('书：两个来源各一份；在一处恢复，另一处的标记一起撤', () async {
      _writeEpub(at('x/a.epub'), 'Alpha');
      _writeEpub(at('y/b.epub'), 'Alpha', body: 'Second copy.');
      final int s1 = await addSource(SourceLibraryKind.book, root: at('x'));
      final int s2 = await addSource(SourceLibraryKind.book, root: at('y'));
      expect(await scan(s1), 1);
      expect(await scan(s2), 0);
      await userDeletesBook();
      expect(await scan(s1), 0);
      expect(await scan(s2), 0);
      expect(await removed(s1), <String>['a']);
      expect(await removed(s2), <String>['b']);
      await restoreAll(s1);
      expect(await removed(s2), isEmpty);
      expect(await scan(s1), 1);
      expect(await scan(s2), 0);
      expect(await titles(), <String>['Alpha']);
      // 再删一次照样两处都记得住。
      await userDeletesBook();
      expect(await scan(s2), 0);
      expect(await scan(s1), 0);
    });

    test('自己重新导入其中一份：另一份的标记也不再算移除，再删仍都记得住', () async {
      _writeEpub(at('a.epub'), 'Alpha');
      _writeEpub(at('copy.epub'), 'Alpha', body: 'Second copy.');
      final int source = await addSource(SourceLibraryKind.book);
      await scan(source);
      await userDeletesBook();
      await EpubImporter.importFromFile(db: db, filePath: at('a.epub'));
      expect(await db.dismissedSourceEntries(source), isEmpty);
      await userDeletesBook();
      expect(await scan(source), 0);
      expect(await titles(), isEmpty);
    });

    test('漫画：手动导入（扫没扫过都一样）、两个来源各一卷', () async {
      for (final bool scanned in <bool>[true, false]) {
        final String root = at('manual$scanned');
        _writePage(p.join(root, 'Vol.1', '001.png'));
        final int source = await addSource(SourceLibraryKind.manga, root: root);
        await MangaImporter.importFromImageFolder(
          db: db,
          imageDirPath: p.join(root, 'Vol.1'),
        );
        if (scanned) expect(await scan(source), 0);
        await userDeletesBook();
        expect(await scan(source), 0, reason: 'scanned=$scanned');
        expect(await removed(source), <String>['Vol.1']);
        await restoreAll(source);
        expect(await scan(source), 1);
        await db.deleteEpubBook((await db.getAllEpubBooks()).single.bookKey);
      }

      _writePage(at('m1/Same/001.png'));
      _writePage(at('m2/Same/001.png'));
      final int s1 = await addSource(SourceLibraryKind.manga, root: at('m1'));
      final int s2 = await addSource(SourceLibraryKind.manga, root: at('m2'));
      expect(await scan(s1), 1);
      expect(await scan(s2), 0);
      await userDeletesBook();
      expect(await scan(s1), 0);
      expect(await scan(s2), 0);
      await restoreAll(s2);
      expect(await scan(s2), 1);
    });

    test('有声书来源里的书：手动导入正文后删，整个书目录不再回来', () async {
      for (final bool scanned in <bool>[true, false]) {
        final String root = at('ab$scanned');
        final String epub = p.join(root, 'Book', 'book.epub');
        _writeEpub(epub, 'Listen');
        File(
          p.join(root, 'Book', '01.mp3'),
        ).writeAsBytesSync(List<int>.filled(16, 0));
        File(p.join(root, 'Book', 'book.srt')).writeAsStringSync(
          '1\n00:00:00,000 --> 00:00:02,000\nHello world.\n\n',
        );
        final int source = await addSource(
          SourceLibraryKind.audiobook,
          root: root,
        );
        await EpubImporter.importFromFile(db: db, filePath: epub);
        if (scanned) await scan(source);
        await userDeletesBook();
        await scan(source);
        expect(await titles(), isEmpty, reason: 'scanned=$scanned');
        final RemovedSourceItem item = (await removedSourceItems(
          db,
          source,
        )).single;
        expect(item.relPaths, <String>['Book']);
        await restoreAll(source);
        await scan(source);
        expect(await titles(), <String>['Listen']);
        await userDeletesBook();
      }
    });

    test('游戏：手动添加、来源没扫过就移除；同目录另一个游戏不受影响', () async {
      for (final String exe in <String>[
        'ATRI/atri.exe',
        'Two/one.exe',
        'Two/two.exe',
      ]) {
        File(at(exe))
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(<int>[0]);
      }
      final int source = await addSource(SourceLibraryKind.game);
      final GalgameRepository repo = GalgameRepository(db);
      final GalgameEntry atri = newGalgameEntryFromExe(
        at('ATRI/atri.exe'),
        now: DateTime(2026),
      );
      await repo.addAll(<GalgameEntry>[atri]);
      await repo.remove(atri.id);
      await scan(source);
      expect(await removed(source), <String>['ATRI']);
      final GalgameRow two = (await db.getAllGalgames()).single;
      expect(two.name, 'Two');

      final GalgameEntry second = newGalgameEntryFromExe(
        at(
          rootRegistry.localPathOrEmpty(two.exePath).endsWith('one.exe')
              ? 'Two/two.exe'
              : 'Two/one.exe',
        ),
        now: DateTime(2027),
      );
      await repo.addAll(<GalgameEntry>[second]);
      await repo.remove(second.id);
      await scan(source);
      expect((await db.getAllGalgames()).single.id, two.id);
      expect(await removed(source), <String>['ATRI']);

      await restoreAll(source);
      await scan(source);
      expect(await db.getAllGalgames(), hasLength(2));
    });

    test('视频：建来源之前就手动加进库的', () async {
      File(at('a.mp4')).writeAsBytesSync(<int>[1]);
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: const Value<String>('video/manual'),
          title: const Value<String>('a'),
          videoPath: Value<StoredPath>(rootRegistry.toStored(at('a.mp4'))),
        ),
      );
      final int source = await addSource(SourceLibraryKind.video);
      await userDeletesVideos(<String>['video/manual']);
      expect(await scan(source), 0);
      expect(await removed(source), <String>['a']);
      await restoreAll(source);
      expect(await scan(source), 1);
    });

    test('不是用户删的不记：关联随条目作废，重扫照常导入', () async {
      _writeEpub(at('a.epub'), 'Alpha');
      await EpubImporter.importFromFile(db: db, filePath: at('a.epub'));
      final int source = await addSource(SourceLibraryKind.book);
      await scan(source);
      await db.deleteEpubBook('Alpha');
      expect(await removed(source), isEmpty);
      expect(await scan(source), 1);
      expect(await rolesOf(source), <String>['a.epub:primary']);
    });
  });

  test('两次扫描之间同一位置直接换成另一个文件：照常导入', () async {
    _writeEpub(at('a.epub'), 'Alpha');
    final int source = await addSource(SourceLibraryKind.book);
    await scan(source);
    await userDeletesBook();
    _writeEpub(at('a.epub'), 'Beta', body: 'Another, longer book entirely.');
    expect(await scan(source), 1);
    expect((await db.getAllEpubBooks()).single.title, 'Beta');
  });

  test('目录里多出文件还是同一个目录：散图卷加一页不会因此回来', () async {
    _writePage(at('Vol.1/001.png'));
    final int source = await addSource(SourceLibraryKind.manga);
    await scan(source);
    await userDeletesBook();
    _writePage(at('Vol.1/002.png'));
    expect(await scan(source), 0);
  });

  test('删除包在更大的事务里：指纹在开事务之前取好', () async {
    _writeEpub(at('a.epub'), 'Alpha');
    final int source = await addSource(SourceLibraryKind.book);
    await scan(source);
    final EpubBookRow book = (await db.getAllEpubBooks()).single;
    await db.withSourceDismissalFingerprints(
      mediaTypes: kBookRowSourceMediaTypes,
      uids: <String>[book.uid],
      action: () => db.transaction(() async {
        // 事务里再碰磁盘就会读到这份改过的内容。
        File(at('a.epub')).writeAsBytesSync(<int>[1, 2, 3]);
        await db.deleteEpubBook(book.bookKey, tombstone: true);
      }),
    );
    final String? fingerprint = (await db.dismissedSourceEntries(
      source,
    )).single.contentFp;
    expect(fingerprint, isNotNull);
    expect(fingerprint, isNot(localSourceContentFingerprint(at('a.epub'))));
  });

  test('有声书连原始音频一起删：有声书来源不留标记，书籍来源里的正文照记', () async {
    _writeEpub(at('Book/book.epub'), 'Listen');
    File(at('Book/01.mp3')).writeAsBytesSync(List<int>.filled(16, 0));
    File(
      at('Book/book.srt'),
    ).writeAsStringSync('1\n00:00:00,000 --> 00:00:02,000\nHello world.\n\n');
    final int audiobooks = await addSource(SourceLibraryKind.audiobook);
    final int books = await addSource(SourceLibraryKind.book);
    await scan(audiobooks);
    await scan(books);
    final DeleteBookResult result = await ReaderFushiSource.instance.deleteBook(
      db: db,
      bookKey: (await db.getAllEpubBooks()).single.bookKey,
      thumbnailsDirectory: tmp,
      deleteLocalFiles: true,
      compactDatabase: false,
    );
    expect(result.deleted, isTrue);
    expect(File(at('Book/01.mp3')).existsSync(), isFalse);
    expect(await db.dismissedSourceEntries(audiobooks), isEmpty);
    expect(await removed(books), <String>['book']);
    // 之后往同一目录放回新的一套：有声书来源照常导入。
    File(at('Book/01.mp3')).writeAsBytesSync(List<int>.filled(32, 0));
    await scan(audiobooks);
    expect(await db.getAllEpubBooks(), hasLength(1));
  });
}
