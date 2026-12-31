import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'package:fushi/src/storage/android_library_db_witness.dart';
import 'package:fushi/src/storage/android_stray_library_merge.dart';
import 'package:fushi/src/storage/app_paths.dart';

import '../helpers/test_storage_roots.dart';

/// 拍板台 review-library-anchor-both-roots（承接 BUG-5375 / #4356）：Android 两个书库根
/// 都有文件时，用主库存量路径作证选根，并把散在落选根里的书并回来。
void main() {
  const String internal = AppPaths.androidDocumentsLocationInternal;
  const String external = AppPaths.androidDocumentsLocationExternal;

  test('tallyRoots：只在恰好一个根存在的尾段才给那个根记票', () {
    final Set<String> existing = <String>{
      p.join('/a', 'fushi_books', 'k1'),
      p.join('/b', 'fushi_books', 'k2'),
      p.join('/c', 'fushi_books', 'k2'),
      p.join('/c', 'fushi_books', 'k3'),
    };
    final ({int sampled, List<int> onlyIn}) v =
        AndroidLibraryDbWitness.tallyRoots(
          storedPaths: <String>[
            'fushi-root://documents/fushi_books/k1',
            'fushi-root://documents/fushi_books/k2',
            'fushi-root://androidAltDocuments/fushi_books/k3',
            // v182 裸绝对路径：按落在哪个候选根下取 rel。
            '/b/fushi_books/k4',
          ],
          roots: <String>['/a', '/b', '/c'],
          exists: existing.contains,
        );
    expect(v.sampled, 4);
    expect(v.onlyIn, <int>[1, 0, 1]);
  });

  group('reconcileAndroidDocumentsLocation 两边都有书时听主库的', () {
    test('主库里的书多数只在另一个根 → 改到另一个根', () {
      expect(
        AppPaths.reconcileAndroidDocumentsLocation(
          anchored: internal,
          anchoredHasLibrary: true,
          otherHasLibrary: true,
          dbWitness: const AndroidLibraryDbWitness(
            sampled: 12,
            onlyInAnchored: 2,
            onlyInOther: 10,
          ),
        ),
        external,
        reason: '锚点错指期间往错根导入了 2 本，真书库 10 本在外部：必须回到外部',
      );
    });

    test('平局（中断迁移的完整副本）/ 多数在锚定根 / 没有证据 → 沿用锚点', () {
      for (final AndroidLibraryDbWitness? w in <AndroidLibraryDbWitness?>[
        const AndroidLibraryDbWitness(
          sampled: 5,
          onlyInAnchored: 0,
          onlyInOther: 0,
        ),
        const AndroidLibraryDbWitness(
          sampled: 5,
          onlyInAnchored: 3,
          onlyInOther: 2,
        ),
        null,
      ]) {
        expect(
          AppPaths.reconcileAndroidDocumentsLocation(
            anchored: external,
            anchoredHasLibrary: true,
            otherHasLibrary: true,
            dbWitness: w,
          ),
          external,
          reason: '$w',
        );
      }
    });

    test('只有一边有书时不看主库（原判据不变）', () {
      const AndroidLibraryDbWitness w = AndroidLibraryDbWitness(
        sampled: 3,
        onlyInAnchored: 0,
        onlyInOther: 3,
      );
      expect(
        AppPaths.reconcileAndroidDocumentsLocation(
          anchored: external,
          anchoredHasLibrary: true,
          otherHasLibrary: false,
          dbWitness: w,
        ),
        external,
      );
      expect(
        AppPaths.reconcileAndroidDocumentsLocation(
          anchored: external,
          anchoredHasLibrary: false,
          otherHasLibrary: true,
        ),
        internal,
      );
    });
  });

  group('libraryRelativeTail', () {
    const List<String> roots = <String>[
      '/data/user/0/app/app_flutter',
      '/storage/emulated/0/Android/data/app/files/data',
    ];

    test('v183 逻辑路径：归书库根的直接取 rel，不倒推', () {
      expect(
        AndroidLibraryDbWitness.libraryRelativeTail(
          'fushi-root://documents/fushi_books/Bk',
          roots,
        ),
        'fushi_books/Bk',
      );
      expect(
        AndroidLibraryDbWitness.libraryRelativeTail(
          'fushi-root://androidAltDocuments/audiobooks/Bk/a.mp3',
          roots,
        ),
        'audiobooks/Bk/a.mp3',
      );
      for (final String s in <String>[
        'fushi-root://documents/fushi_books',
        'fushi-root://support/fushi_books/Bk',
        'fushi-src://3/fushi_books/Bk',
        'content://media/fushi_books/Bk',
        'fushi-root://nope/fushi_books/Bk',
      ]) {
        expect(
          AndroidLibraryDbWitness.libraryRelativeTail(s, roots),
          isNull,
          reason: s,
        );
      }
    });

    test('v182 裸绝对路径 / fushi-ext：按所在的候选根取 rel（最长前缀，认 /data/data 别名）', () {
      expect(
        AndroidLibraryDbWitness.libraryRelativeTail(
          '/data/data/app/app_flutter/fushi_books/Bk',
          roots,
          // 别名知识来自宿主根表（生产缺省 `AppDatabaseHostContexts.pathAliases`）。
          aliases: const <PathPrefixAlias>[
            PathPrefixAlias('/data/data/app', '/data/user/0/app'),
          ],
        ),
        'fushi_books/Bk',
      );
      expect(
        AndroidLibraryDbWitness.libraryRelativeTail(
          'fushi-ext:/storage/emulated/0/Android/data/app/files/data/audiobooks/Bk/a.mp3',
          roots,
        ),
        'audiobooks/Bk/a.mp3',
      );
      // 根自己的路径里出现同名段也不误认：rel 相对候选根取。
      expect(
        AndroidLibraryDbWitness.libraryRelativeTail(
          '/x/videos/data/audiobooks/Bk/a.mp3',
          <String>['/x/videos/data'],
        ),
        'audiobooks/Bk/a.mp3',
      );
    });

    test('不在任何候选根下 / 相对路径 / 只有首段 / 不计证据的运行目录 → null', () {
      for (final String s in <String>[
        '',
        'fushi_books/Bk',
        '/storage/emulated/0/Movies/a.mp4',
        '/x/fushi_books/Bk',
        '/data/user/0/app/app_flutter/fushi_books',
        '/data/user/0/app/app_flutter/fushiExport/a.epub',
        'fushi-root://documents/fushiExport/a.epub',
      ]) {
        expect(
          AndroidLibraryDbWitness.libraryRelativeTail(s, roots),
          isNull,
          reason: s,
        );
      }
    });

    test('开库后的对账只认书库根（documents）下的逻辑路径', () {
      expect(
        AndroidLibraryDbWitness.managedRelativeTail(
          'fushi-root://documents/fushi_books/Bk',
        ),
        'fushi_books/Bk',
      );
      for (final String s in <String>[
        'fushi-root://androidAltDocuments/fushi_books/Bk',
        'fushi-ext:/x/fushi_books/Bk',
        '/x/fushi_books/Bk',
      ]) {
        expect(
          AndroidLibraryDbWitness.managedRelativeTail(s),
          isNull,
          reason: s,
        );
      }
    });
  });

  test('*.fushi-part 半截文件不算书库证据', () {
    expect(AppPaths.isLibraryEvidenceFileName('a.mp3.fushi-part'), isFalse);
    expect(AppPaths.isLibraryEvidenceFileName('a.mp3'), isTrue);
  });

  group('磁盘 + 真主库', () {
    late Directory tmp;
    late Directory support;
    late Directory internalRoot;
    late Directory externalRoot;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('fushi_anchor_witness_');
      support = Directory(p.join(tmp.path, 'files'))..createSync();
      internalRoot = Directory(p.join(tmp.path, 'app_flutter', 'Fushi', 'data'))
        ..createSync(recursive: true);
      externalRoot = Directory(p.join(tmp.path, 'ext', 'files', 'data'))
        ..createSync(recursive: true);
    });

    tearDown(() {
      restoreEmptyTestStorageRoots();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    File bookFile(Directory root, String key, [String name = 'a.html']) =>
        File(p.join(root.path, 'fushi_books', key, name));

    void writeBook(Directory root, String key, {String body = 'hello'}) {
      bookFile(root, key)
        ..createSync(recursive: true)
        ..writeAsStringSync(body);
    }

    Future<void> seed(Map<String, Directory> books) async {
      final FushiDatabase db = FushiDatabase(support.path);
      try {
        for (final MapEntry<String, Directory> e in books.entries) {
          final String dir = p.join(e.value.path, 'fushi_books', e.key);
          await db.insertEpubBook(
            EpubBooksCompanion.insert(
              bookKey: e.key,
              title: e.key,
              epubPath: p.join(dir, 'o.epub'),
              extractDir: rootRegistry.toStored(dir),
              chapterCount: 1,
              chaptersJson: '["c"]',
              importedAt: 0,
            ),
          );
        }
      } finally {
        await db.close();
      }
    }

    Future<Map<String, String>> extractDirs() async {
      final FushiDatabase db = FushiDatabase(support.path);
      try {
        return <String, String>{
          for (final EpubBookRow r in await db.getAllEpubBooks())
            r.bookKey: rootRegistry.localPathOrEmpty(r.extractDir),
        };
      } finally {
        await db.close();
      }
    }

    test('锚点错指内部期间往内部导入了 1 本，外部是真书库 → 主库作证改回外部', () async {
      // 真书库在外部（3 本）；锚点被冲回内部后，用户又往内部导入了 1 本。
      for (final String k in <String>['A', 'B', 'C']) {
        writeBook(externalRoot, k);
      }
      writeBook(internalRoot, 'New');
      await seed(<String, Directory>{
        'A': externalRoot,
        'B': externalRoot,
        'C': externalRoot,
        'New': internalRoot,
      });

      final AndroidLibraryDbWitness? w = await AndroidLibraryDbWitness.probe(
        supportRoot: support,
        anchoredRoot: internalRoot,
        otherRoot: externalRoot,
      );
      expect(w, isNotNull, reason: '只读另开连接必须读得到刚写完的主库');
      expect(w!.sampled, 4);
      expect(w.onlyInAnchored, 1);
      expect(w.onlyInOther, 3);
      expect(
        AppPaths.reconcileAndroidDocumentsLocation(
          anchored: internal,
          anchoredHasLibrary: await AppPaths.hasLibraryFiles(
            internalRoot,
            onTimeout: true,
          ),
          otherHasLibrary: await AppPaths.hasLibraryFiles(
            externalRoot,
            onTimeout: false,
          ),
          dbWitness: w,
        ),
        external,
        reason: '旧判据（两边都有 = 迁移中断，沿用锚点）在这里永远停在错的内部根',
      );
    });

    test('主库不存在 → 没有证据', () async {
      expect(
        await AndroidLibraryDbWitness.readStoredLibraryPaths(support),
        isNull,
      );
    });

    test('合并：散书搬回书库根、库内路径改写、落选根清空', () async {
      writeBook(externalRoot, 'A');
      writeBook(internalRoot, 'New', body: 'stray');
      // 中断复制留下的半截文件 + 一份逐字节相同的副本。
      writeBook(internalRoot, 'A');
      File(
        p.join(internalRoot.path, 'fushi_books', 'A', 'big.bin.fushi-part'),
      ).writeAsStringSync('half');
      // 按生产宿主登记受管根（`AppDatabaseHostContexts.liveRoots`）：合并在宿主选定书库根
      // （外部）之后跑，落选根登记成 androidAltDocuments（只覆盖合并会搬的顶层项）。
      rootRegistry.reset();
      rootRegistry.registerRoots(
        StorageRootTable(
          <StorageRootId, String>{
            StorageRootId.documents: externalRoot.path,
            StorageRootId.androidAltDocuments: internalRoot.path,
            StorageRootId.support: support.path,
          },
          scopes: <StorageRootId, Set<String>>{
            StorageRootId.androidAltDocuments:
                AndroidStrayLibraryMerge.mergedTopLevelNames,
          },
        ),
      );
      await seed(<String, Directory>{'A': externalRoot, 'New': internalRoot});

      final FushiDatabase db = FushiDatabase(support.path);
      final AndroidStrayMergeOutcome outcome;
      try {
        outcome = await AndroidStrayLibraryMerge.run(
          db: db,
          libraryRoot: externalRoot,
          strayRoot: internalRoot,
        );
      } finally {
        await db.close();
      }
      expect(
        outcome.status,
        AndroidStrayMergeStatus.merged,
        reason: outcome.describe(),
      );
      expect(outcome.plan!.moves, hasLength(1));
      expect(outcome.plan!.duplicates, hasLength(1));
      expect(outcome.plan!.partials, hasLength(1));

      expect(bookFile(externalRoot, 'New').readAsStringSync(), 'stray');
      expect(bookFile(externalRoot, 'A').readAsStringSync(), 'hello');
      expect(
        await AppPaths.hasLibraryFiles(internalRoot, onTimeout: true),
        isFalse,
        reason: '并完之后落选根里不再有书，下次启动不再走两边都有的分支',
      );
      final Map<String, String> dirs = await extractDirs();
      expect(dirs['New'], p.join(externalRoot.path, 'fushi_books', 'New'));
      expect(dirs['A'], p.join(externalRoot.path, 'fushi_books', 'A'));
      expect(Directory(dirs['New']!).existsSync(), isTrue);
      // 改的是根，不是路径：散书行从落选根换到书库根，rel 原样。
      final FushiDatabase check = FushiDatabase(support.path);
      try {
        final EpubBookRow row = (await check.getAllEpubBooks()).firstWhere(
          (EpubBookRow r) => r.bookKey == 'New',
        );
        expect(
          row.extractDir!.encode(),
          'fushi-root://documents/fushi_books/New',
        );
      } finally {
        await check.close();
      }
    });

    test('合并：暂存件落盘失败 → 不改库、不删源（BUG-6404）', () async {
      writeBook(externalRoot, 'A');
      writeBook(internalRoot, 'New', body: 'stray');
      await seed(<String, Directory>{'A': externalRoot, 'New': internalRoot});
      final FushiDatabase db = FushiDatabase(support.path);
      final List<String> flushed = <String>[];
      final AndroidStrayMergeOutcome outcome;
      try {
        outcome = await AndroidStrayLibraryMerge.run(
          db: db,
          libraryRoot: externalRoot,
          strayRoot: internalRoot,
          flushFile: (String path) async {
            flushed.add(path);
            throw const FileSystemException('EIO');
          },
        );
      } finally {
        await db.close();
      }
      expect(outcome.status, AndroidStrayMergeStatus.failed);
      expect(flushed, hasLength(1));
      expect(File(flushed.single).existsSync(), isFalse, reason: '暂存件已清');
      expect(bookFile(internalRoot, 'New').readAsStringSync(), 'stray');
      expect(bookFile(externalRoot, 'New').existsSync(), isFalse);
      expect(
        (await extractDirs())['New'],
        p.join(internalRoot.path, 'fushi_books', 'New'),
      );
    });

    test('合并：同名文件内容不同 → 整次放弃，磁盘与主库一个字节都不动', () async {
      writeBook(externalRoot, 'A', body: 'library');
      writeBook(internalRoot, 'A', body: 'different');
      writeBook(internalRoot, 'New', body: 'stray');
      await seed(<String, Directory>{'A': externalRoot, 'New': internalRoot});

      final FushiDatabase db = FushiDatabase(support.path);
      final AndroidStrayMergeOutcome outcome;
      try {
        outcome = await AndroidStrayLibraryMerge.run(
          db: db,
          libraryRoot: externalRoot,
          strayRoot: internalRoot,
        );
      } finally {
        await db.close();
      }
      expect(outcome.status, AndroidStrayMergeStatus.conflicted);
      expect(outcome.plan!.conflicts, <String>[
        p.join('fushi_books', 'A', 'a.html'),
      ]);
      expect(bookFile(internalRoot, 'A').readAsStringSync(), 'different');
      expect(bookFile(internalRoot, 'New').readAsStringSync(), 'stray');
      expect(bookFile(externalRoot, 'New').existsSync(), isFalse);
      expect(
        (await extractDirs())['New'],
        p.join(internalRoot.path, 'fushi_books', 'New'),
      );
    });

    test('合并：长度相同、内容不同也算冲突（逐字节比），整次放弃', () async {
      writeBook(externalRoot, 'A', body: 'aaaa');
      writeBook(internalRoot, 'A', body: 'aaab');
      writeBook(internalRoot, 'New', body: 'stray');
      await seed(<String, Directory>{'A': externalRoot, 'New': internalRoot});

      final FushiDatabase db = FushiDatabase(support.path);
      final AndroidStrayMergeOutcome outcome;
      try {
        outcome = await AndroidStrayLibraryMerge.run(
          db: db,
          libraryRoot: externalRoot,
          strayRoot: internalRoot,
        );
      } finally {
        await db.close();
      }
      expect(outcome.status, AndroidStrayMergeStatus.conflicted);
      expect(bookFile(internalRoot, 'A').readAsStringSync(), 'aaab');
      expect(bookFile(externalRoot, 'New').existsSync(), isFalse);
      expect(
        (await extractDirs())['New'],
        p.join(internalRoot.path, 'fushi_books', 'New'),
      );
    });

    test('合并：复制到书库根失败（空间不够等）→ 撤掉暂存件，主库与落选根原样', () async {
      writeBook(externalRoot, 'A');
      writeBook(internalRoot, 'New1', body: 'one');
      writeBook(internalRoot, 'New2', body: 'two');
      await seed(<String, Directory>{
        'A': externalRoot,
        'New1': internalRoot,
        'New2': internalRoot,
      });
      // 让其中一本的暂存件写不进去：暂存件路径上已有同名目录，复制必然失败。
      Directory(
        p.join(externalRoot.path, 'fushi_books', 'New2', 'a.html.fushi-part'),
      ).createSync(recursive: true);

      final FushiDatabase db = FushiDatabase(support.path);
      final AndroidStrayMergeOutcome outcome;
      try {
        outcome = await AndroidStrayLibraryMerge.run(
          db: db,
          libraryRoot: externalRoot,
          strayRoot: internalRoot,
        );
      } finally {
        await db.close();
      }
      expect(outcome.status, AndroidStrayMergeStatus.failed);
      expect(
        bookFile(internalRoot, 'New1').readAsStringSync(),
        'one',
        reason: '源一个都不能删',
      );
      expect(bookFile(internalRoot, 'New2').readAsStringSync(), 'two');
      expect(bookFile(externalRoot, 'New1').existsSync(), isFalse);
      expect(
        File('${bookFile(externalRoot, 'New1').path}.fushi-part').existsSync(),
        isFalse,
        reason: '已写好的暂存件要撤掉',
      );
      final Map<String, String> dirs = await extractDirs();
      expect(
        dirs['New1'],
        p.join(internalRoot.path, 'fushi_books', 'New1'),
        reason: '主库不能先于文件改写：改了就指向书库根里不存在的书',
      );
      expect(dirs['New2'], p.join(internalRoot.path, 'fushi_books', 'New2'));
    });

    test('合并后再作证结论不变（尾段计票与路径前缀无关，不会来回翻）', () async {
      writeBook(externalRoot, 'A');
      writeBook(externalRoot, 'B');
      writeBook(internalRoot, 'New');
      await seed(<String, Directory>{
        'A': externalRoot,
        'B': externalRoot,
        'New': internalRoot,
      });
      final AndroidLibraryDbWitness? before =
          await AndroidLibraryDbWitness.probe(
            supportRoot: support,
            anchoredRoot: externalRoot,
            otherRoot: internalRoot,
          );
      expect(before!.favorsOther, isFalse);

      // 模拟合并做到一半崩溃：库内路径已改写，文件还没搬。
      final FushiDatabase db = FushiDatabase(support.path);
      try {
        await db.updateEpubBookContentPaths(
          'New',
          epubPath: p.join(externalRoot.path, 'fushi_books', 'New', 'o.epub'),
          extractDir: rootRegistry.toStored(
            p.join(externalRoot.path, 'fushi_books', 'New'),
          ),
        );
      } finally {
        await db.close();
      }
      final AndroidLibraryDbWitness? after =
          await AndroidLibraryDbWitness.probe(
            supportRoot: support,
            anchoredRoot: externalRoot,
            otherRoot: internalRoot,
          );
      expect(after!.onlyInAnchored, before.onlyInAnchored);
      expect(after.onlyInOther, before.onlyInOther);
    });
    test('主库全表作证：错根里最新导入的书多于旧抽样上限，也不会盖过真书库的老书', () async {
      // 真书库在外部、导入得早（rowid 小）；锚点错指内部期间又导入了一大批（rowid 大）。
      // 曾经只取每表最新 1000 行，新书占满样本 → 判内部、整库往错根搬。
      const int oldBooks = 1100;
      const int strayBooks = 1000;
      // 先让 FushiDatabase 建好表（schema 以它为准），再用裸连接批量灌行。
      final FushiDatabase created = FushiDatabase(support.path);
      try {
        await created.getAllEpubBooks();
      } finally {
        await created.close();
      }
      final sqlite.Database raw = sqlite.sqlite3.open(
        p.join(support.path, fushiDatabaseFileName),
      );
      try {
        raw.execute('BEGIN');
        final sqlite.PreparedStatement insert = raw.prepare(
          'INSERT INTO epub_books (book_key, title, epub_path, extract_dir, '
          'chapter_count, chapters_json, imported_at) '
          "VALUES (?, ?, ?, ?, 1, '[\"c\"]', 0)",
        );
        void add(Directory root, String key) {
          final String dir = p.join(root.path, 'fushi_books', key);
          Directory(dir).createSync(recursive: true);
          insert.execute(<Object?>[key, key, p.join(dir, 'o.epub'), dir]);
        }

        for (int i = 0; i < oldBooks; i++) {
          add(externalRoot, 'old$i');
        }
        for (int i = 0; i < strayBooks; i++) {
          add(internalRoot, 'new$i');
        }
        insert.dispose();
        raw.execute('COMMIT');
      } finally {
        raw.dispose();
      }

      final AndroidLibraryDbWitness? w = await AndroidLibraryDbWitness.probe(
        supportRoot: support,
        anchoredRoot: internalRoot,
        otherRoot: externalRoot,
        timeout: const Duration(minutes: 1),
      );
      expect(w, isNotNull);
      expect(w!.sampled, oldBooks + strayBooks);
      expect(w.onlyInOther, oldBooks);
      expect(w.onlyInAnchored, strayBooks);
      expect(w.favorsOther, isTrue);
    });
  });
}
