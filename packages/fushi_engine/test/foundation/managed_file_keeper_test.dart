// 受管文件账本的引擎侧（设计 §3.2「回收」）：跟随者排空待分类队列、单一回收器删文件（含
// 锁内权威核对、同名覆盖作废待删、目录墓碑（删到一半失败后接着删）、失败行不饿死后面的待删）、对账（磁盘核对 / 孤儿与
// 墓碑扫描）。真实临时目录 + 内存库。
import 'dart:io';

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/managed_file_keeper.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final ManagedAreaTable _areas = ManagedAreaTable(const <ManagedArea>[
  ManagedArea('video_covers', StorageRootId.support, 'video_covers'),
  ManagedArea('audiobooks', StorageRootId.documents, 'audiobooks'),
  ManagedArea('epub_books', StorageRootId.documents, 'fushi_books'),
]);

void main() {
  late Directory tmp;
  late String support;
  late String documents;
  late FushiDatabase db;
  late ManagedFileKeeper keeper;
  int clock = 0;

  File file(String root, String rel) => File(p.join(root, rel));

  Future<File> write(String root, String rel, {DateTime? modified}) async {
    final File f = file(root, rel);
    await f.parent.create(recursive: true);
    await f.writeAsString(rel);
    if (modified != null) await f.setLastModified(modified);
    return f;
  }

  Future<String?> state(String rel) async =>
      (await db
              .customSelect(
                'SELECT state FROM managed_files WHERE rel_path = ?',
                variables: <Variable<Object>>[Variable<String>(rel)],
              )
              .getSingleOrNull())
          ?.read<String>('state');

  Future<List<String>> rows() async => <String>[
    for (final QueryRow row
        in await db
            .customSelect(
              'SELECT rel_path, state FROM managed_files ORDER BY rel_path',
            )
            .get())
      '${row.read<String>('rel_path')}:${row.read<String>('state')}',
  ];

  Future<void> video(String uid, String? cover) => db.customStatement(
    'INSERT INTO video_books (book_uid, title, video_path, cover_path) '
    'VALUES (?, ?, ?, ?)',
    <Object?>[uid, uid, 'fushi-ext:E:/v/$uid.mkv', cover],
  );

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('managed_keeper_');
    support = p.join(tmp.path, 'support');
    documents = p.join(tmp.path, 'documents');
    rootRegistry.registerRoots(
      StorageRootTable(<StorageRootId, String>{
        StorageRootId.support: support,
        StorageRootId.documents: documents,
      }, managedAreas: _areas),
    );
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    // 时钟：账本时刻都晚于测试里写下的文件（文件 mtime 是墙钟）。
    clock = DateTime.now().millisecondsSinceEpoch + 60000;
    keeper = ManagedFileKeeper(db, now: () => clock);
  });

  tearDown(() async {
    await keeper.stop();
    await db.close();
    rootRegistry.reset();
    await tmp.delete(recursive: true);
  });

  test('删属主：跟随者登记过的封面由回收器删掉、账本行收掉；共享的留到最后一个属主', () async {
    final File a = await write(support, 'video_covers/a.jpg');
    await video('v1', 'fushi-root://support/video_covers/a.jpg');
    await video('v2', 'fushi-root://support/video_covers/a.jpg');
    await keeper.runPass();
    expect(await state('video_covers/a.jpg'), 'live');

    await db.customStatement("DELETE FROM video_books WHERE book_uid = 'v1'");
    await keeper.runPass();
    expect(a.existsSync(), isTrue);

    await db.customStatement("DELETE FROM video_books WHERE book_uid = 'v2'");
    await keeper.runPass();
    expect(a.existsSync(), isFalse);
    expect(await rows(), isEmpty);
  });

  test('删合集：自有封面与附加图（外键级联删行）一起回收；区域外的用户图不登记、不删', () async {
    // 与生产连接同一 PRAGMA：附加图行靠外键级联随合集删。
    final FushiDatabase fk = FushiDatabase.forTesting(
      NativeDatabase.memory(
        setup: (raw) => raw.execute('PRAGMA foreign_keys = ON'),
      ),
    );
    final ManagedFileKeeper k = ManagedFileKeeper(fk, now: () => clock);
    addTearDown(() async {
      await k.stop();
      await fk.close();
    });
    final File own = await write(support, 'video_covers/collections/1.jpg');
    final File disc = await write(
      support,
      'video_covers/collections/1_disc.jpg',
    );
    final File user = await write(tmp.path, 'user/pic.jpg');
    final int id = await fk.createMediaCollection(
      'c',
      collectionType: 'playlist',
    );
    await fk.updateMediaCollectionCoverPath(
      id,
      rootRegistry.toStored(own.path),
    );
    await fk.setCollectionDiscImage(
      id,
      MediaImageKind.discArt,
      rootRegistry.toStored(disc.path),
    );
    final int other = await fk.createMediaCollection(
      'd',
      collectionType: 'playlist',
    );
    await fk.updateMediaCollectionCoverPath(
      other,
      rootRegistry.toStored(user.path),
    );
    await k.runPass();

    await fk.deleteMediaCollection(id);
    await fk.deleteMediaCollection(other);
    await k.runPass();
    expect(own.existsSync(), isFalse);
    expect(disc.existsSync(), isFalse);
    expect(user.existsSync(), isTrue, reason: '受管区之外的文件账本从不登记');
  });

  test('权威核对：待删文件仍被别的路径列指着就复活、不删', () async {
    final File a = await write(support, 'video_covers/a.jpg');
    await video('v1', 'fushi-root://support/video_covers/a.jpg');
    await keeper.runPass();
    // 另一行的**非账本**路径列也指着这张图（账本永远不会为它登记引用）。
    await db.customStatement(
      'INSERT INTO video_books (book_uid, title, video_path) VALUES '
      "('v2', 'v2', 'fushi-root://support/video_covers/a.jpg')",
    );
    await db.customStatement("DELETE FROM video_books WHERE book_uid = 'v1'");
    expect(await state('video_covers/a.jpg'), 'pending_delete');
    final ManagedReconcileReport report = await keeper.reconcile();
    expect(a.existsSync(), isTrue);
    expect(await state('video_covers/a.jpg'), 'live');
    expect(report.reclaim.reclaimed, 0);
  });

  test('同名覆盖：释放之后又被写过的文件作废待删、不删；再跑回收 / 对账也不删', () async {
    await video('v1', 'fushi-root://support/video_covers/a.jpg');
    final File a = await write(support, 'video_covers/a.jpg');
    await keeper.runPass();
    await db.customStatement(
      "UPDATE video_books SET cover_path = NULL WHERE book_uid = 'v1'",
    );
    // 触发器记的释放时刻是库里的墙钟；把它拨回去，模拟「释放之后文件又被写过」（新属主
    // 行还没落库）。账本时钟只比文件 mtime 晚一点：上一版把释放时刻推到「现在」，下一轮
    // mtime 就早于它、照删不误。
    final int now = DateTime.now().millisecondsSinceEpoch;
    await db.customStatement(
      'UPDATE managed_files SET state_since = ? WHERE rel_path = ?',
      <Object?>[now - 60000, 'video_covers/a.jpg'],
    );
    await a.setLastModified(DateTime.fromMillisecondsSinceEpoch(now));
    clock = now + 1000;
    await keeper.runPass();
    expect(a.existsSync(), isTrue);
    expect(await rows(), isEmpty, reason: '待删作废：账本行删掉、文件留着');

    clock += 1000;
    await keeper.runPass();
    expect(a.existsSync(), isTrue, reason: '再跑一轮也不删');
    final ManagedReconcileReport report = await keeper.reconcile();
    expect(a.existsSync(), isTrue, reason: '对账扫描不把刚写下的未登记文件当孤儿');
    expect(report.orphans, 0);

    // 新内容的属主行落库：经待分类队列重新登记，live。
    await video('v2', 'fushi-root://support/video_covers/a.jpg');
    await keeper.runPass();
    expect(await state('video_covers/a.jpg'), 'live');
    expect(a.existsSync(), isTrue);
  });

  test('目录：先改名成墓碑再递归删，账本行收掉', () async {
    await write(documents, 'audiobooks/s1/01.mp3');
    await db.customStatement(
      'INSERT INTO srt_books (uid, title, audio_root, srt_path, imported_at, '
      "book_key, audiobook_id) VALUES ('s1', 's1', "
      "'fushi-root://documents/audiobooks/s1', 'fushi-ext:E:/s.srt', 1, '', "
      "'srt:s1')",
    );
    await keeper.runPass();
    expect(await state('audiobooks/s1'), 'live');
    await db.customStatement("DELETE FROM srt_books WHERE uid = 's1'");
    await keeper.runPass();
    expect(
      Directory(p.join(documents, 'audiobooks', 's1')).existsSync(),
      isFalse,
    );
    expect(
      Directory(p.join(documents, 'audiobooks')).listSync(),
      isEmpty,
      reason: '墓碑也删掉了',
    );
    expect(await rows(), isEmpty);
  });

  test('墓碑删到一半失败后 mtime 被刷新：下一轮照样接着删，不当同名覆盖作废', () async {
    // 上一轮改名成墓碑后递归删到一半失败（目录里有文件被占用）或中途崩溃：账本记着墓碑、
    // 释放时刻沿用改名前的，删掉的子项把墓碑目录的 mtime 刷成了删的那一刻。
    const String tombRel =
        'audiobooks/s1$kManagedReclaimTombstoneMarker'
        '1000';
    final int now = DateTime.now().millisecondsSinceEpoch;
    await db.customStatement(
      'INSERT INTO managed_files (root_id, rel_path, area_id, state, '
      "state_since, created_at, attempts, last_error) VALUES ('documents', ?, "
      "'audiobooks', 'pending_delete', ?, 1, 1, 'in use')",
      <Object>[tombRel, now - 60000],
    );
    await write(documents, '$tombRel/01.mp3');
    final File deleted = await write(documents, '$tombRel/02.mp3');
    await deleted.delete();
    final Directory tomb = Directory(p.join(documents, tombRel));
    expect(
      tomb.statSync().modified.millisecondsSinceEpoch,
      greaterThan(now - 60000),
      reason: '前提：删子项刷新了墓碑目录的 mtime',
    );
    clock = now + 1000;
    await keeper.runPass();
    expect(tomb.existsSync(), isFalse, reason: '墓碑按构造就是被释放的内容，接着删掉');
    expect(await rows(), isEmpty, reason: '删完才收账本行');
  });

  test('对账：磁盘上不在的置 missing、补 bytes；扫目录把旧孤儿交给回收器', () async {
    await write(support, 'video_covers/a.jpg');
    await video('v1', 'fushi-root://support/video_covers/a.jpg');
    await video('v2', 'fushi-root://support/video_covers/gone.jpg');
    final DateTime old = DateTime.now().subtract(const Duration(days: 2));
    final File orphan = await write(
      support,
      'video_covers/orphan.jpg',
      modified: old,
    );
    final File fresh = await write(support, 'video_covers/fresh.jpg');
    final File meta = await write(
      support,
      'video_covers/cover_meta.json',
      modified: old,
    );
    final ManagedReconcileReport report = await keeper.reconcile();
    expect(report.missing, 1);
    expect(report.orphans, 1);
    expect(orphan.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue, reason: '刚写下的不算孤儿');
    expect(meta.existsSync(), isTrue, reason: '只扫图片');
    expect(await rows(), <String>[
      'video_covers/a.jpg:live',
      'video_covers/gone.jpg:missing',
    ]);
    final Map<String, ManagedAreaUsage> usage = await keeper.ledger
        .usageByArea();
    expect(usage['video_covers']!.files, 2);
    expect(usage['video_covers']!.measuredBytes, 'video_covers/a.jpg'.length);
  });

  test('属主写下后在跟随者登记前就被删（导入失败后补偿删行）：目录照样由回收器删掉', () async {
    final Directory book = Directory(p.join(documents, 'fushi_books', 'bk'));
    await write(documents, 'fushi_books/bk/ch1.xhtml');
    keeper.start();
    await db.customStatement(
      'INSERT INTO epub_books (book_key, title, epub_path, extract_dir, '
      "chapter_count, chapters_json, imported_at) VALUES ('bk', 'bk', "
      "'book.epub', 'fushi-root://documents/fushi_books/bk', 0, '[]', 1)",
    );
    await db.customStatement("DELETE FROM epub_books WHERE book_key = 'bk'");
    await keeper.runPass();
    expect(book.existsSync(), isFalse);
    expect(await rows(), isEmpty);
    expect(
      Directory(p.join(documents, 'fushi_books')).listSync(),
      isEmpty,
      reason: '墓碑也删掉了',
    );
  });

  test('删不掉的待删再多也不饿死后面的：新的待删照样轮得到', () async {
    // 一批落在本机没有的根上的待删（tryResolve 为 null，每轮都删失败），释放得比后面的早。
    await db.batch((b) {
      for (int i = 0; i < 260; i++) {
        b.customStatement(
          'INSERT INTO managed_files (root_id, rel_path, area_id, state, '
          "state_since, created_at) VALUES ('androidAltDocuments', ?, "
          "'audiobooks', 'pending_delete', 1, 1)",
          <Object>['audiobooks/x$i'],
        );
      }
    });
    await keeper.runPass();
    final File a = await write(support, 'video_covers/a.jpg');
    await video('v1', 'fushi-root://support/video_covers/a.jpg');
    await keeper.runPass();
    expect(await state('video_covers/a.jpg'), 'live');
    await db.customStatement("DELETE FROM video_books WHERE book_uid = 'v1'");
    await keeper.runPass();
    expect(a.existsSync(), isFalse);
    expect(await state('video_covers/a.jpg'), isNull);
    final QueryRow failed = await db
        .customSelect(
          'SELECT COUNT(*) AS n, MIN(attempts) AS lo FROM managed_files '
          "WHERE root_id = 'androidAltDocuments'",
        )
        .getSingle();
    expect(failed.read<int>('n'), 260);
    expect(failed.read<int>('lo'), greaterThanOrEqualTo(1));
  });

  test('对账收回收器自己的残留墓碑（改名后、删完前进程被杀，账本行已丢）', () async {
    final ManagedFileKeeper sweeper = ManagedFileKeeper(
      db,
      now: () => clock,
      orphanMinAge: Duration.zero,
    );
    await write(documents, 'audiobooks/s1.fushi-reclaim-5/01.mp3');
    await write(documents, 'audiobooks/s2/01.mp3');
    final ManagedReconcileReport report = await sweeper.reconcile();
    expect(report.orphans, 1);
    expect(
      Directory(
        p.join(documents, 'audiobooks', 's1.fushi-reclaim-5'),
      ).existsSync(),
      isFalse,
    );
    expect(
      Directory(p.join(documents, 'audiobooks', 's2')).existsSync(),
      isTrue,
      reason: '没登记的有声书目录不当孤儿（可能由书键哈希认领）',
    );
    await sweeper.stop();
  });

  test('宿主没给区域表时 start 抛（装配错误，不静默）', () async {
    final ManagedFileKeeper bare = ManagedFileKeeper(
      db,
      areas: ManagedAreaTable.none,
    );
    expect(bare.start, throwsStateError);
  });
}
