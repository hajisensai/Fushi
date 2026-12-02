// 受管文件账本的引擎侧（设计 §3.2「回收」）：跟随者补登记、单一回收器删文件（含权威核对、
// 同名覆盖推迟、目录墓碑）、对账（磁盘核对 / 孤儿扫描）。真实临时目录 + 内存库。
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
    // 合集借用了同一张图，但跟随者还没来得及登记（直接写库、不经 runPass）。
    await db.customStatement(
      'INSERT INTO media_collections (id, name, cover_path, created_at) '
      "VALUES (1, 'c', 'fushi-root://support/video_covers/a.jpg', 1)",
    );
    await db.customStatement("DELETE FROM video_books WHERE book_uid = 'v1'");
    expect(await state('video_covers/a.jpg'), 'pending_delete');
    final ManagedReconcileReport report = await keeper.reconcile();
    expect(a.existsSync(), isTrue);
    expect(await state('video_covers/a.jpg'), 'live');
    expect(report.reclaim.reclaimed, 0);
  });

  test('同名覆盖：释放之后又被写过的文件推迟、不删', () async {
    await video('v1', 'fushi-root://support/video_covers/a.jpg');
    final File a = await write(support, 'video_covers/a.jpg');
    await keeper.runPass();
    clock = DateTime.now().millisecondsSinceEpoch - 60000;
    await db.customStatement(
      "UPDATE video_books SET cover_path = NULL WHERE book_uid = 'v1'",
    );
    // 触发器记的释放时刻是库里的墙钟；把它拨回去，模拟「释放之后文件又被写过」。
    await db.customStatement(
      'UPDATE managed_files SET state_since = ? WHERE rel_path = ?',
      <Object?>[clock, 'video_covers/a.jpg'],
    );
    await keeper.runPass();
    expect(a.existsSync(), isTrue);
    expect(await state('video_covers/a.jpg'), 'pending_delete');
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

  test('宿主没给区域表时 start 抛（装配错误，不静默）', () async {
    final ManagedFileKeeper bare = ManagedFileKeeper(
      db,
      areas: ManagedAreaTable.none,
    );
    expect(bare.start, throwsStateError);
  });
}
