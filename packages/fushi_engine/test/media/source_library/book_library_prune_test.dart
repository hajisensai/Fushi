import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart'
    show
        classifyLocalSourceDirectory,
        scanPlanBookFoundRelPaths,
        scanPlanMangaFoundRelPaths;
import 'package:fushi_engine/media/source_library/book_library_prune.dart';
import 'package:fushi_engine/media/source_library/library_prune_guard.dart';
import 'package:fushi_engine/media/source_library/source_entry_store.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 书 / 漫画根的扫描对账：`book_library_prune.dart` 的来源成员表认领、存量认领与回收；
/// 成员工作集（`SourceEntryIndex`）的落盘与扫描轮次。
///
/// 现象出处：无头服务端扫描书 / 漫画根入库后，用户删掉源 EPUB / 漫画卷，服务端仍保留
/// 原条目——导入把正文拷进 `fushi_books/`，行里记不住源文件，此前书 / 漫画根完全不对账。
void main() {
  late FushiDatabase db;
  late Directory tmp;
  late Directory libraryRoot;
  late int sourceId;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    tmp = Directory.systemTemp.createTempSync('fushi_book_prune_');
    libraryRoot = Directory(p.join(tmp.path, 'library'))..createSync();
    final Directory documents = Directory(p.join(tmp.path, 'documents'))
      ..createSync();
    enginePaths = FixedEnginePaths(
      documents: documents,
      support: documents,
      temp: documents,
    );
    EpubStorage.debugBaseDirectoryOverride = null;
    sourceId = await db.insertMediaSource(
      MediaSourcesCompanion(
        label: const Value('b'),
        mediaKind: const Value('book'),
        rootPath: Value(libraryRoot.path),
        createdAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
  });

  tearDown(() async {
    await db.close();
    EpubStorage.debugBaseDirectoryOverride = null;
    enginePaths = const UninstalledEnginePaths();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// 在库根写一个源文件，并插一行「扫描导入」过的书（正文副本落在 fushi_books 下）。
  Future<String> addBook(
    String rel, {
    int? owner = -1,
    String format = 'epub',
    String? epubPath,
    bool writeSource = true,
  }) async {
    final String src = p.join(libraryRoot.path, rel);
    if (writeSource) {
      File(src)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('x');
    }
    final String title = p.basenameWithoutExtension(rel);
    final String extractDir = await EpubStorage.bookDirectory(title);
    File(p.join(extractDir, 'content.opf')).writeAsStringSync('x');
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: title,
        title: title,
        epubPath: epubPath ?? p.basename(rel),
        extractDir: rootRegistry.toStored(extractDir),
        chapterCount: 1,
        chaptersJson: '[]',
        importedAt: 0,
        format: Value(format),
        sourceId: Value<int?>(owner == -1 ? sourceId : owner),
      ),
    );
    return (await db.getEpubBook(title))!.uid;
  }

  Future<SourceEntryIndex> loadIndex([int? id]) =>
      SourceEntryIndex.load(db, id ?? sourceId, SourceLibraryKind.book);

  Future<SourceEntryIndex> indexOf(Map<String, String> entries) async {
    final SourceEntryIndex index = SourceEntryIndex.empty(
      sourceId,
      SourceLibraryKind.book,
    );
    entries.forEach(index.put);
    await index.save(db);
    return index;
  }

  /// 与扫描同一条路径：按扫描计划给出的现存集合收尾一轮（对账自己不列目录，BUG-5658），
  /// 再对账。
  Future<LibraryPruneReport> prune({
    bool force = false,
    bool dryRun = false,
    Set<String>? baseline,
    LibraryPruneThreshold threshold = const LibraryPruneThreshold(),
  }) async {
    final Set<String> found = libraryRoot.existsSync()
        ? scanPlanBookFoundRelPaths(
            libraryRoot.path,
            (await classifyLocalSourceDirectory(
              libraryRoot.path,
              kind: SourceLibraryKind.book,
              includePdf: true,
            )).plan,
          )
        : <String>{};
    final SourceEntryIndex index = await loadIndex();
    await index.save(db, seen: found);
    return pruneMissingBookRows(
      db: db,
      sourceId: sourceId,
      root: libraryRoot,
      kind: SourceLibraryKind.book,
      index: index,
      baselineBookUids: baseline,
      threshold: threshold,
      force: force,
      dryRun: dryRun,
    );
  }

  test('源 EPUB 删掉 → 回收书行与正文副本；其它书、源文件、墓碑都不动', () async {
    final String keep = await addBook('keep.epub');
    final String drop = await addBook('sub/drop.epub');
    await indexOf(<String, String>{'keep.epub': keep, 'sub/drop.epub': drop});
    final EpubBookRow dropRow = (await db.getEpubBook('drop'))!;
    File(p.join(libraryRoot.path, 'sub', 'drop.epub')).deleteSync();
    Directory(p.join(libraryRoot.path, 'sub')).deleteSync();

    final LibraryPruneReport report = await prune();

    expect(report.skipped, isFalse, reason: '$report');
    expect(report.considered, 2);
    expect(report.deleted, 1);
    expect(await db.getEpubBook('drop'), isNull);
    expect(await db.getEpubBook('keep'), isNotNull);
    expect(
      Directory(rootRegistry.localPathOrEmpty(dropRow.extractDir)).existsSync(),
      isTrue,
      reason: '解压目录归受管文件账本回收（删行触发器释放引用、回收器删），对账只删行',
    );
    expect(File(p.join(libraryRoot.path, 'keep.epub')).existsSync(), isTrue);
    expect(
      await db.select(db.bookTombstones).get(),
      isEmpty,
      reason: '源文件没了是本机事实，不写备份墓碑',
    );
    final SourceEntryIndex after = await loadIndex();
    expect(after.entries, <String, String>{'keep.epub': keep});
  });

  test('不属于本来源的书（手动导入 / 别的库根）即便被索引指着也不删', () async {
    await addBook('keep.epub');
    final String manual = await addBook('manual.epub', owner: null);
    final String other = await addBook('other.epub', owner: 999);
    await indexOf(<String, String>{
      'keep.epub': (await db.getEpubBook('keep'))!.uid,
      'manual.epub': manual,
      'other.epub': other,
    });
    File(p.join(libraryRoot.path, 'manual.epub')).deleteSync();
    File(p.join(libraryRoot.path, 'other.epub')).deleteSync();

    final LibraryPruneReport report = await prune();

    expect(report.deleted, 0);
    expect(await db.getEpubBook('manual'), isNotNull);
    expect(await db.getEpubBook('other'), isNotNull);
  });

  test('没被索引认领的本来源书不动（存量行没法判归属）', () async {
    await addBook('keep.epub');
    await addBook('legacy.epub');
    await indexOf(<String, String>{
      'keep.epub': (await db.getEpubBook('keep'))!.uid,
    });
    File(p.join(libraryRoot.path, 'legacy.epub')).deleteSync();

    expect((await prune()).deleted, 0);
    expect(await db.getEpubBook('legacy'), isNotNull);
  });

  test('一本书被两个源认领：删掉一个不算失效，死条目从索引清掉', () async {
    final String uid = await addBook('a/book.epub');
    File(p.join(libraryRoot.path, 'b', 'book.epub'))
      ..parent.createSync()
      ..writeAsStringSync('x');
    File(p.join(libraryRoot.path, 'a', 'other.txt')).writeAsStringSync('x');
    await indexOf(<String, String>{'a/book.epub': uid, 'b/book.epub': uid});
    File(p.join(libraryRoot.path, 'a', 'book.epub')).deleteSync();

    final LibraryPruneReport report = await prune();

    expect(report.deleted, 0);
    expect(await db.getEpubBook('book'), isNotNull);
    expect((await loadIndex()).entries, <String, String>{'b/book.epub': uid});
  });

  test('护栏：库根不存在 / 库根里一个源都没有 → 拒绝；force 越过', () async {
    final String uid = await addBook('only.epub');
    await indexOf(<String, String>{'only.epub': uid});
    File(p.join(libraryRoot.path, 'only.epub')).deleteSync();

    final LibraryPruneReport empty = await prune();
    expect(empty.skipped, isTrue);
    expect(empty.skipReason, contains('no book files'));

    libraryRoot.deleteSync(recursive: true);
    final LibraryPruneReport missing = await prune();
    expect(missing.skipped, isTrue);
    expect(missing.skipReason, contains('library root missing'));
    expect(await db.getEpubBook('only'), isNotNull);

    final LibraryPruneReport forced = await prune(force: true);
    expect(forced.deleted, 1);
    expect(await db.getEpubBook('only'), isNull);
  });

  test('护栏：子目录被清空（子挂载点掉线）→ 不可达、不删', () async {
    await addBook('keep.epub');
    final String uid = await addBook('disk2/vol.epub');
    await indexOf(<String, String>{
      'keep.epub': (await db.getEpubBook('keep'))!.uid,
      'disk2/vol.epub': uid,
    });
    File(p.join(libraryRoot.path, 'disk2', 'vol.epub')).deleteSync();

    final LibraryPruneReport report = await prune();

    expect(report.deleted, 0);
    expect(report.unreachable, 1);
    expect(await db.getEpubBook('vol'), isNotNull);
    expect(
      (await loadIndex()).uidOf('disk2/vol.epub'),
      uid,
      reason: '不可达的源条目要留着，挂回来还是同一本',
    );
  });

  test('护栏：失效占比过高 → 拒绝；基线外的书不进分母', () async {
    final Map<String, String> entries = <String, String>{};
    for (int i = 0; i < 12; i++) {
      entries['b$i.epub'] = await addBook('b$i.epub');
    }
    await indexOf(entries);
    for (int i = 1; i < 12; i++) {
      File(p.join(libraryRoot.path, 'b$i.epub')).deleteSync();
    }

    final LibraryPruneReport blocked = await prune();
    expect(blocked.skipped, isTrue);
    expect(blocked.skipReason, contains('exceeds threshold'));
    expect((await db.getEpubBook('b1')), isNotNull);

    final LibraryPruneReport dry = await prune(force: true, dryRun: true);
    expect(dry.missing, 11);
    expect(dry.deleted, 0);
    expect((await db.getEpubBook('b1')), isNotNull);

    final LibraryPruneReport onlyBaseline = await prune(
      baseline: <String>{entries['b0.epub']!, entries['b1.epub']!},
    );
    expect(onlyBaseline.considered, 2);
    expect(onlyBaseline.deleted, 1);
    expect(await db.getEpubBook('b1'), isNull);
    expect(await db.getEpubBook('b2'), isNotNull);
  });

  test('索引里指向已不在库的书的条目会被丢掉', () async {
    final String uid = await addBook('gone.epub');
    await addBook('keep.epub');
    await indexOf(<String, String>{
      'gone.epub': uid,
      'keep.epub': (await db.getEpubBook('keep'))!.uid,
    });
    await db.deleteEpubBook('gone'); // 用户在客户端删了这本书

    await prune();

    expect((await loadIndex()).entries.keys, <String>['keep.epub']);
  });

  group('adoptExistingBookForSource（存量回填）', () {
    test('无来源 + 同名 + 源文件名一致 → 认领并归到本来源', () async {
      final String uid = await addBook('legacy.epub', owner: null);

      final String? adopted = await adoptExistingBookForSource(
        db: db,
        sourceId: sourceId,
        proposedTitle: 'legacy',
        format: BookFormat.epub,
        sourceFileName: 'legacy.epub',
      );

      expect(adopted, uid);
      expect((await db.getEpubBook('legacy'))!.sourceId, sourceId);
    });

    test('源文件名不一致 / 属于别的来源 / 格式不同 → 不认领', () async {
      await addBook('upload.epub', owner: null, epubPath: 'renamed.epub');
      await addBook('owned.epub', owner: 999);
      await addBook('vol.epub', owner: null, format: 'manga');

      expect(
        await adoptExistingBookForSource(
          db: db,
          sourceId: sourceId,
          proposedTitle: 'upload',
          format: BookFormat.epub,
          sourceFileName: 'upload.epub',
        ),
        isNull,
      );
      expect(
        await adoptExistingBookForSource(
          db: db,
          sourceId: sourceId,
          proposedTitle: 'owned',
          format: BookFormat.epub,
          sourceFileName: 'owned.epub',
        ),
        isNull,
      );
      expect(
        await adoptExistingBookForSource(
          db: db,
          sourceId: sourceId,
          proposedTitle: 'vol',
          format: BookFormat.epub,
          sourceFileName: 'vol.epub',
        ),
        isNull,
      );
      expect((await db.getEpubBook('upload'))!.sourceId, isNull);
    });

    test('漫画按标题 + 格式认领', () async {
      final String uid = await addBook(
        'Vol 1',
        owner: null,
        format: 'manga',
        epubPath: 'manga.json',
        writeSource: false,
      );
      expect(
        await adoptExistingBookForSource(
          db: db,
          sourceId: sourceId,
          proposedTitle: 'Vol 1',
          format: BookFormat.manga,
        ),
        uid,
      );
    });
  });

  test('bookSourceRelPath：正斜杠、库根本身为 .', () {
    expect(
      bookSourceRelPath(
        libraryRoot.path,
        p.join(libraryRoot.path, 'a', 'b.epub'),
      ),
      'a/b.epub',
    );
    expect(bookSourceRelPath(libraryRoot.path, libraryRoot.path), '.');
  });

  // 漫画首扫逐卷落盘：只写改过的那几行（与来源大小无关），收尾时写回其余改动。
  group('成员工作集的落盘（persist / save）', () {
    test('persist 只写指定的脏行；重新 load 读回认领 / 负向结果 / 签名', () async {
      final SourceEntryIndex index = SourceEntryIndex.empty(
        sourceId,
        SourceLibraryKind.manga,
      )..put('base.cbz', 'uid-base');
      await index.save(db);

      index
        ..put('a.cbz', 'uid-a')
        ..putSignature('a.cbz', 'sig-a')
        ..reject('dict.zip', 's:1|m:2')
        ..put('later.cbz', 'uid-later');
      await index.persist(db, <String>['a.cbz', 'dict.zip']);

      final SourceEntryIndex loaded = await SourceEntryIndex.load(
        db,
        sourceId,
        SourceLibraryKind.manga,
      );
      expect(loaded.uidOf('base.cbz'), 'uid-base');
      expect(loaded.uidOf('a.cbz'), 'uid-a');
      expect(loaded.signatureOf('a.cbz'), 'sig-a');
      expect(loaded.isRejected('dict.zip', 's:1|m:2'), isTrue);
      expect(loaded.uidOf('dict.zip'), isNull);
      expect(loaded.uidOf('later.cbz'), isNull, reason: '没 persist 的改动还没落盘');

      await index.save(db);
      expect((await loadIndex()).uidOf('later.cbz'), 'uid-later');
      final Map<String, SourceEntryRow> rows = <String, SourceEntryRow>{
        for (final SourceEntryRow r in await SourceEntryStore(
          db,
        ).entriesOf(sourceId))
          r.relPath: r,
      };
      expect(rows['a.cbz']!.entryRole, SourceEntryRole.primary.dbValue);
      expect(rows['a.cbz']!.mediaType, 'manga');
      expect(rows['a.cbz']!.unitSignature, 'sig-a');
      expect(rows['dict.zip']!.entryRole, SourceEntryRole.rejected.dbValue);
      expect(rows['dict.zip']!.contentFp, 's:1|m:2');
    });

    test('link：只记「就是那一条」，不算认领；条目不在库了随之作废', () async {
      final SourceEntryIndex index =
          SourceEntryIndex.empty(sourceId, SourceLibraryKind.book)
            ..put('a.epub', 'uid-a')
            ..link('a.epub', 'uid-other')
            ..link('copy.epub', 'uid-a')
            ..link('manual.epub', 'uid-manual', signature: 'sig');
      await index.save(db, seen: <String>{'a.epub'});

      Future<Map<String, String>> roles() async => <String, String>{
        for (final SourceEntryRow r in await SourceEntryStore(
          db,
        ).entriesOf(sourceId))
          r.relPath: '${r.entryRole}:${r.mediaUid}',
      };
      expect(await roles(), <String, String>{
        'a.epub': 'primary:uid-a',
        'copy.epub': 'duplicate:uid-a',
        'manual.epub': 'duplicate:uid-manual',
      });

      final SourceEntryIndex loaded = await loadIndex();
      expect(loaded.entries, <String, String>{'a.epub': 'uid-a'});
      expect(loaded.relsOf('uid-a'), <String>['a.epub']);
      expect(loaded.uidOf('manual.epub'), isNull);
      expect(loaded.signatureOf('manual.epub'), isNull);

      loaded.retainUids(<String>{'uid-a'});
      loaded.put('copy.epub', 'uid-copy');
      await loaded.save(db);
      expect(await roles(), <String, String>{
        'a.epub': 'primary:uid-a',
        'copy.epub': 'primary:uid-copy',
      });
    });

    test('撤掉认领 / 负向结论的行从表里删掉；来源之间互不串', () async {
      final int other = await db.insertMediaSource(
        MediaSourcesCompanion(
          label: const Value('o'),
          mediaKind: const Value('book'),
          rootPath: Value(p.join(tmp.path, 'other')),
          createdAt: Value(DateTime.now().millisecondsSinceEpoch),
        ),
      );
      final SourceEntryIndex mine = await indexOf(<String, String>{
        'x.epub': 'u1',
        'y.epub': 'u2',
      });
      await (SourceEntryIndex.empty(
        other,
        SourceLibraryKind.book,
      )..put('x.epub', 'u9')).save(db);

      mine.remove('x.epub');
      await mine.save(db);

      expect((await loadIndex()).entries, <String, String>{'y.epub': 'u2'});
      expect((await loadIndex(other)).entries, <String, String>{
        'x.epub': 'u9',
      });
    });

    test('收尾一轮扫描：没见到的标缺失并记首次时刻，见到的回到在场、记轮次', () async {
      final SourceEntryIndex index = await indexOf(<String, String>{
        'a.epub': 'ua',
        'b.epub': 'ub',
      });
      await index.save(
        db,
        seen: <String>{'a.epub'},
        now: DateTime.fromMillisecondsSinceEpoch(1000),
      );
      expect(index.isMissing('b.epub'), isTrue);
      expect(index.isMissing('a.epub'), isFalse);
      expect(index.roundFoundAny, isTrue);

      // 第二轮仍缺：首次缺失时刻不变；b 回来了：回到在场。
      final SourceEntryIndex again = await loadIndex();
      expect(again.isMissing('b.epub'), isTrue, reason: '缺失状态落盘');
      await again.save(
        db,
        seen: <String>{'a.epub'},
        now: DateTime.fromMillisecondsSinceEpoch(2000),
      );
      final List<SourceEntryRow> missing = await SourceEntryStore(
        db,
      ).missingOf(sourceId);
      expect(missing.single.relPath, 'b.epub');
      expect(missing.single.firstMissingAt, 1000);

      final SourceEntryIndex third = await loadIndex();
      await third.save(db, seen: <String>{'a.epub', 'b.epub'});
      expect(await SourceEntryStore(db).missingOf(sourceId), isEmpty);
      final MediaSourceRow source = (await (db.select(
        db.mediaSources,
      )..where(($MediaSourcesTable t) => t.id.equals(sourceId))).getSingle());
      expect(source.lastScanId, 3);
      expect(
        (await SourceEntryStore(db).entriesOf(
          sourceId,
        )).map((SourceEntryRow r) => r.lastSeenScanId).toSet(),
        <int?>{3},
      );
    });
  });

  group('负向结果表（不是本类媒体的源）', () {
    test('随成员表落库读回；指纹变了 / 拿不到指纹都要重判', () async {
      final SourceEntryIndex index =
          SourceEntryIndex.empty(sourceId, SourceLibraryKind.manga)
            ..put('a.cbz', 'uid-a')
            ..reject('dict.zip', 's:10|m:20');
      await index.save(db);

      final SourceEntryIndex loaded = await loadIndex();
      expect(loaded.uidOf('a.cbz'), 'uid-a');
      expect(loaded.isRejected('dict.zip', 's:10|m:20'), isTrue);
      expect(
        loaded.isRejected('dict.zip', 's:11|m:20'),
        isFalse,
        reason: '指纹变了 = 文件被换过，必须重判',
      );
      expect(
        loaded.isRejected('dict.zip', null),
        isFalse,
        reason: '拿不到指纹时宁可重判',
      );

      loaded.put('dict.zip', 'uid-dict');
      expect(loaded.rejected, isEmpty, reason: '同一个源只有一种身份：认领取代负向结论');
    });

    test('只有负向结果时也落库；源不在场了随之作废', () async {
      final SourceEntryIndex index =
          SourceEntryIndex.empty(sourceId, SourceLibraryKind.manga)
            ..reject('dict.zip', 'e:"abc"')
            ..reject('gone.zip', 'e:"def"');
      await index.save(db);
      final SourceEntryIndex loaded = await loadIndex();
      expect(
        loaded.rejected.keys,
        unorderedEquals(<String>['dict.zip', 'gone.zip']),
      );

      loaded.retainRejected(<String>{'dict.zip'});
      expect(loaded.rejected.keys, <String>['dict.zip']);
    });

    test('单元签名：随成员表落库读回；条目被移除 / 书不在库时一并作废', () async {
      final SourceEntryIndex index =
          SourceEntryIndex.empty(sourceId, SourceLibraryKind.book)
            ..put('BookA', 'uid-a')
            ..putSignature('BookA', 'sig-a')
            ..put('BookB', 'uid-b')
            ..putSignature('BookB', 'sig-b')
            ..putSignature('Unclaimed', 'sig-x');
      await index.save(db);

      final SourceEntryIndex loaded = await loadIndex();
      expect(loaded.signatureOf('BookA'), 'sig-a');
      expect(loaded.signatureOf('BookB'), 'sig-b');

      loaded.remove('BookA');
      expect(loaded.signatureOf('BookA'), isNull);
      loaded.retainUids(<String>{});
      expect(loaded.signatureOf('BookB'), isNull, reason: '书没了签名也作废');

      expect(loaded.signatureOf('Unclaimed'), isNull, reason: '签名只记在认领了条目的源上');
    });

    test('指纹：ETag 优先；大小 / 时刻能拿几样拼几样；一样都没有为 null', () {
      expect(sourceContentFingerprint(etag: '"x"', sizeBytes: 1), 'e:"x"');
      expect(sourceContentFingerprint(sizeBytes: 3, modifiedAt: 4), 's:3|m:4');
      expect(sourceContentFingerprint(sizeBytes: 3), 's:3|m:-');
      expect(sourceContentFingerprint(), isNull);
    });
  });

  group('isDuplicateSourceBook（重复判据 = 标题 + 来源路径）', () {
    Future<SourceDuplicateVerdict> judge(
      SourceEntryIndex index,
      String rel, {
      required String title,
      required Set<String> present,
    }) => isDuplicateSourceBook(
      db: db,
      index: index,
      sourceId: sourceId,
      rel: rel,
      proposedTitle: title,
      format: BookFormat.manga,
      presentRels: present,
    );

    test('本来源另一个仍在场的文件已认领 → 不是重复（换名另导）', () async {
      final String uid = await addBook(
        'SeriesA/Vol 1.cbz',
        format: 'manga',
        epubPath: 'manga.json',
      );
      final SourceEntryIndex index = SourceEntryIndex.empty(
        sourceId,
        SourceLibraryKind.book,
      )..put('SeriesA/Vol 1.cbz', uid);

      final SourceDuplicateVerdict verdict = await judge(
        index,
        'SeriesB/Vol 1.cbz',
        title: 'Vol 1',
        present: <String>{'SeriesA/Vol 1.cbz', 'SeriesB/Vol 1.cbz'},
      );
      expect(verdict.kind, SourceDuplicateKind.otherSourceFile);
      expect(verdict.isDuplicate, isFalse);
    });

    test('认领它的旧路径已不在场（文件挪了）/ 没被认领的本来源旧行 → 同一个源', () async {
      final String uid = await addBook(
        'Vol 1.cbz',
        format: 'manga',
        epubPath: 'manga.json',
      );
      final SourceEntryIndex moved = SourceEntryIndex.empty(
        sourceId,
        SourceLibraryKind.book,
      )..put('old/Vol 1.cbz', uid);
      expect(
        (await judge(
          moved,
          'new/Vol 1.cbz',
          title: 'Vol 1',
          present: <String>{'new/Vol 1.cbz'},
        )).kind,
        SourceDuplicateKind.sameSource,
      );
      expect(
        (await judge(
          SourceEntryIndex.empty(sourceId, SourceLibraryKind.book),
          'Vol 1.cbz',
          title: 'Vol 1',
          present: <String>{'Vol 1.cbz'},
        )).isDuplicate,
        isTrue,
      );
    });

    test('别的来源 / 手动导入（无来源）之外的格式 → 按重复处理（foreign）', () async {
      await addBook('x.cbz', owner: sourceId + 99, format: 'manga');
      expect(
        (await judge(
          SourceEntryIndex.empty(sourceId, SourceLibraryKind.book),
          'x.cbz',
          title: 'x',
          present: <String>{'x.cbz'},
        )).kind,
        SourceDuplicateKind.foreign,
      );
    });

    test('标题没被占 → none', () async {
      expect(
        (await judge(
          SourceEntryIndex.empty(sourceId, SourceLibraryKind.book),
          'y.cbz',
          title: 'y',
          present: <String>{'y.cbz'},
        )).kind,
        SourceDuplicateKind.none,
      );
    });
  });

  test('漫画根的现存集合含单文件卷（与扫描器登记进索引的源同一份计划）', () async {
    final Directory series = Directory(p.join(libraryRoot.path, 'Veil'))
      ..createSync();
    File(p.join(series.path, 'v1.cbz')).writeAsBytesSync(<int>[0]);
    File(p.join(series.path, 'v2.zip')).writeAsBytesSync(<int>[0]);
    Directory(p.join(libraryRoot.path, 'm')).createSync();
    File(p.join(libraryRoot.path, 'm', 'a.mokuro')).writeAsStringSync('{}');
    final Directory loose = Directory(p.join(libraryRoot.path, 'loose'))
      ..createSync();
    File(p.join(loose.path, '001.png')).writeAsBytesSync(<int>[0]);

    // 垃圾条目（AppleDouble `._`）与扫描同样不算源。
    File(p.join(series.path, '._v3.cbz')).writeAsBytesSync(<int>[0]);
    expect(
      scanPlanMangaFoundRelPaths(
        libraryRoot.path,
        (await classifyLocalSourceDirectory(
          libraryRoot.path,
          kind: SourceLibraryKind.manga,
          includePdf: true,
        )).plan,
      ),
      <String>{'m/a.mokuro', 'Veil/v1.cbz', 'Veil/v2.zip', 'loose'},
    );
  });
}
