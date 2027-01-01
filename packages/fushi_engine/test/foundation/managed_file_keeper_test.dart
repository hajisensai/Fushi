// 受管文件账本的引擎侧（设计 §3.2「回收」）：跟随者排空待分类队列、单一回收器删文件（含
// 锁内权威核对、同名覆盖作废待删、目录墓碑（删到一半失败后接着删）、失败行不饿死后面的待删）、对账（磁盘核对 / 孤儿与
// 墓碑扫描）。真实临时目录 + 内存库。
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max;

import 'package:drift/drift.dart' show Value, QueryRow, Variable;
import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart' show AudiobookStorage;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/managed_file_keeper.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show localVideoFileCandidates;
import 'package:fushi_engine/storage/storage_ledger_view.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';

final ManagedAreaTable _areas = ManagedAreaTable(const <ManagedArea>[
  ManagedArea('video_covers', StorageRootId.support, 'video_covers'),
  ManagedArea('audiobooks', StorageRootId.documents, 'audiobooks'),
  ManagedArea('epub_books', StorageRootId.documents, 'fushi_books'),
  ManagedArea(kPickedVideoCopiesArea, StorageRootId.support, 'imported_videos'),
  ManagedArea(kInboxImportsArea, StorageRootId.documents, 'inbox_imports'),
  ManagedArea('game_covers', StorageRootId.documents, 'game_covers'),
]);

/// 记下每次落盘那一刻 [watched] 还在不在：删文件必须排在落盘之后。
final class _FlushRecordingDatabase extends FushiDatabase {
  _FlushRecordingDatabase() : super.forTesting(NativeDatabase.memory());

  final List<FileSystemEntity> watched = <FileSystemEntity>[];
  final List<List<bool>> flushes = <List<bool>>[];

  /// 非空时落盘失败。
  Object? failure;

  @override
  Future<void> flushCommitsToDisk() async {
    flushes.add(<bool>[
      for (final FileSystemEntity e in watched) e.existsSync(),
    ]);
    if (failure case final Object error) {
      Error.throwWithStackTrace(error, StackTrace.current);
    }
  }
}

/// 在下一次「拿写锁」的那一刻（锁还没拿到）插进一件事：确定地排出「别的写入刚好赶在
/// 这把锁之前提交」的先后，不靠睡眠。
final class _LockHookDatabase extends FushiDatabase {
  _LockHookDatabase() : super.forTesting(NativeDatabase.memory());

  final List<Future<void> Function()?> beforeLocks =
      <Future<void> Function()?>[];

  /// 拿过几次写锁。
  int locks = 0;

  @override
  Future<void> acquireWriteLock() async {
    if (beforeLocks.isNotEmpty) await beforeLocks.removeAt(0)?.call();
    locks++;
    await super.acquireWriteLock();
  }
}

void main() {
  late Directory tmp;
  late String support;
  late String documents;
  late FushiDatabase db;
  late ManagedFileKeeper keeper;
  int clock = 0;

  File file(String root, String rel) => File(p.join(root, rel));

  /// 库触发器记释放时刻用的钟（毫秒，与 `managed_file_triggers.dart` 同一表达式）。
  Future<int> databaseNow() async =>
      (await db
              .customSelect(
                "SELECT CAST((julianday('now') - 2440587.5) * 86400000 AS "
                'INTEGER) AS ms',
              )
              .getSingle())
          .read<int>('ms');

  Future<File> write(String root, String rel, {DateTime? modified}) async {
    final File f = file(root, rel);
    await f.parent.create(recursive: true);
    await f.writeAsString(rel);
    if (modified != null) await f.setLastModified(modified);
    // 释放时刻由库触发器按 SQLite 的钟记，它按浮点儒略日截断，常比文件系统的钟早 1 毫秒：
    // 写完紧接着删行会被判成「释放后又写过」。等库的钟走到这次写入（文件与所在目录）再返回。
    final int written = <int>[
      (await f.stat()).modified.millisecondsSinceEpoch,
      (await f.parent.stat()).modified.millisecondsSinceEpoch,
    ].reduce(max);
    while (modified == null && await databaseNow() < written) {}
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

  test('回收先把释放引用的提交落盘再删文件；落盘失败一个都不删；没有要删的不落盘', () async {
    final _FlushRecordingDatabase recording = _FlushRecordingDatabase();
    final ManagedFileKeeper k = ManagedFileKeeper(recording, now: () => clock);
    addTearDown(() async {
      await k.stop();
      await recording.close();
    });
    final File a = await write(support, 'video_covers/a.jpg');
    final File b = await write(support, 'video_covers/b.jpg');
    recording.watched.addAll(<File>[a, b]);
    for (final String name in <String>['a', 'b']) {
      await recording.customStatement(
        'INSERT INTO video_books (book_uid, title, video_path, cover_path) '
        'VALUES (?, ?, ?, ?)',
        <Object?>[
          name,
          name,
          'fushi-ext:E:/v/$name.mkv',
          'fushi-root://support/video_covers/$name.jpg',
        ],
      );
    }
    await k.runPass();
    expect(recording.flushes, isEmpty);

    recording.failure = const FileSystemException('flush refused');
    await recording.customStatement('DELETE FROM video_books');
    await k.runPass();
    expect(a.existsSync() && b.existsSync(), isTrue);

    recording
      ..failure = null
      ..flushes.clear();
    await k.runPass();
    expect(a.existsSync() || b.existsSync(), isFalse);
    expect(recording.flushes, <List<bool>>[
      <bool>[true, true],
    ], reason: '一页一次，落盘时两个文件都还在');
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

  // 拍板台 design-b3-d3-playlist-ledger：选择器副本与 iOS 收件箱批次只由账本回收，
  // 删视频行的仓库路径不再自己删副本（VideoBookRepository 只删用户勾选的原件）。
  test('视频副本：video_path / playlist_json 成员里的选择器副本与收件箱批次由回收器删；原件不碰', () async {
    final File picked = await write(support, 'imported_videos/v1/0/a.mp4');
    final File inbox = await write(documents, 'inbox_imports/video/b1/b.mp4');
    final File ep1 = await write(support, 'imported_videos/p/0/ep1.mp4');
    final File ep2 = await write(documents, 'inbox_imports/video/b2/ep2.mp4');
    final File own = await write(tmp.path, 'user/own.mp4');
    for (final String batch in <String>['b1', 'b2']) {
      await write(
        documents,
        'inbox_imports/video/$batch/$kInboxBatchImportedMarker',
      );
    }
    expect(localVideoFileCandidates(videoPath: inbox.path), isEmpty);
    expect(localVideoFileCandidates(videoPath: picked.path), isEmpty);
    Future<void> row(
      String uid,
      String path, {
      String? list,
    }) => db.customStatement(
      'INSERT INTO video_books (book_uid, title, video_path, playlist_json) '
      'VALUES (?, ?, ?, ?)',
      <Object?>[uid, uid, path, list],
    );
    await row('v1', rootRegistry.toStored(picked.path).encode());
    await row('v2', rootRegistry.toStored(inbox.path).encode());
    await row(
      'video/playlist/p',
      '',
      list: jsonEncode(<Map<String, String>>[
        for (final File f in <File>[ep1, ep2, own])
          <String, String>{'path': rootRegistry.toStored(f.path).encode()},
      ]),
    );
    await keeper.runPass();
    expect(await state('imported_videos/v1/0/a.mp4'), 'live');
    expect(await state('inbox_imports/video/b1'), 'live');
    expect(await state('imported_videos/p/0/ep1.mp4'), 'live');
    expect(await state('inbox_imports/video/b2'), 'live');

    await db.customStatement('DELETE FROM video_books');
    await keeper.runPass();
    expect(picked.existsSync(), isFalse);
    expect(inbox.existsSync(), isFalse);
    expect(ep1.existsSync(), isFalse);
    expect(ep2.existsSync(), isFalse);
    expect(own.existsSync(), isTrue, reason: '用户原件不在受管区，账本从不登记');
    expect(await rows(), isEmpty);
  });

  test('视频副本转交给音乐曲目（纯音频搬进音乐库，BUG-4175）：删视频行后曲目还指着就不删', () async {
    final File audio = await write(documents, 'inbox_imports/video/b1/d.flac');
    await write(documents, 'inbox_imports/video/b1/$kInboxBatchImportedMarker');
    final String stored = rootRegistry.toStored(audio.path).encode();
    await db.customStatement(
      'INSERT INTO video_books (book_uid, title, video_path) VALUES (?, ?, ?)',
      <Object?>['v1', 'v1', stored],
    );
    await keeper.runPass();
    await db.customStatement(
      'INSERT INTO music_tracks (track_uid, source_id, path, title, '
      "file_mtime_at, file_size, added_at) VALUES ('t', 4, ?, 'T', 1, 1, 1)",
      <Object?>[stored],
    );
    await db.customStatement("DELETE FROM video_books WHERE book_uid = 'v1'");
    await keeper.runPass();
    await keeper.reconcile();
    expect(audio.existsSync(), isTrue);
    await db.customStatement("DELETE FROM music_tracks WHERE track_uid = 't'");
    await keeper.reconcile();
    expect(audio.parent.existsSync(), isFalse);
  });

  group('收件箱整批回收（BUG-5882）', () {
    const String batch = 'inbox_imports/video/b1';
    Future<void> addVideo(String uid, File member) async {
      await db.customStatement(
        'INSERT INTO video_books (book_uid, title, video_path) VALUES (?, ?, ?)',
        <Object?>[uid, uid, rootRegistry.toStored(member.path).encode()],
      );
    }

    test('主文件与嵌套播放列表共持一个目录，最后一条删除时收掉字幕和完成标记', () async {
      final File first = await write(documents, '$batch/a.mkv');
      final File second = await write(documents, '$batch/sub/b.mp4');
      final File subtitle = await write(documents, '$batch/a.ja.srt');
      final File marker = await write(
        documents,
        '$batch/$kInboxBatchImportedMarker',
      );
      await addVideo('first', first);
      await db.customStatement(
        'INSERT INTO video_books (book_uid, title, video_path, playlist_json) VALUES (?, ?, ?, ?)',
        <Object?>[
          'second',
          'second',
          '',
          jsonEncode(<Map<String, String>>[
            <String, String>{
              'path': rootRegistry.toStored(second.path).encode(),
            },
          ]),
        ],
      );
      await keeper.runPass();
      expect(await rows(), <String>['$batch:live']);
      await db.customStatement(
        "DELETE FROM video_books WHERE book_uid = 'first'",
      );
      await keeper.runPass();
      expect(first.existsSync(), isTrue);
      expect(second.existsSync(), isTrue);
      expect(subtitle.existsSync(), isTrue);
      expect(marker.existsSync(), isTrue);
      await db.customStatement(
        "UPDATE video_books SET cover_path = NULL WHERE book_uid = 'second'",
      );
      await keeper.runPass();
      expect(await state(batch), 'live');
      await db.customStatement(
        "DELETE FROM video_books WHERE book_uid = 'second'",
      );
      await keeper.runPass();
      expect(marker.parent.existsSync(), isFalse);
      expect(await rows(), isEmpty);
    });

    test('不把域目录、批次目录本身或其他域路径认作视频文件', () async {
      for (final String rel in <String>[
        'inbox_imports/video',
        batch,
        'inbox_imports/book/b1/a.epub',
      ]) {
        await db.customStatement(
          'INSERT INTO video_books (book_uid, title, video_path) VALUES (?, ?, ?)',
          <Object?>[rel, rel, 'fushi-root://documents/$rel'],
        );
      }
      await keeper.runPass();
      expect(await rows(), isEmpty);
    });

    test('入队后立即删行，未完成扫描的批次仍可续导', () async {
      final File first = await write(documents, '$batch/a.mp4');
      final File next = await write(documents, '$batch/b.mp4');
      await addVideo('first', first);
      await db.customStatement('DELETE FROM video_books');
      await keeper.runPass();
      await keeper.reconcile();
      expect(first.existsSync(), isTrue);
      expect(next.existsSync(), isTrue);
      await addVideo('next', next);
      await write(documents, '$batch/$kInboxBatchImportedMarker');
      await keeper.runPass();
      await db.customStatement('DELETE FROM video_books');
      await keeper.runPass();
      expect(first.parent.existsSync(), isFalse);
    });

    test('旧版文件键在排空前转为批次键，不遗留孤儿也不抢删同批文件', () async {
      final File old = await write(documents, '$batch/old.mp4');
      final File other = await write(documents, '$batch/other.mkv');
      await write(documents, '$batch/$kInboxBatchImportedMarker');
      await addVideo('other', other);
      await db.customStatement('DELETE FROM managed_file_intake');
      await db.customStatement(
        'INSERT INTO managed_files (root_id,rel_path,area_id,is_dir,state,state_since,created_at) '
        "VALUES ('documents','$batch/old.mp4','inbox_imports',0,'pending_delete',1,1)",
      );
      await keeper.runPass();
      expect(old.existsSync(), isTrue);
      expect(await rows(), <String>['$batch:live']);
      await db.customStatement('DELETE FROM video_books');
      await keeper.runPass();
      expect(other.parent.existsSync(), isFalse);
    });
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
    await write(documents, 'audiobooks/0a1b2c3d/01.mp3');
    await db.customStatement(
      'INSERT INTO srt_books (uid, title, audio_root, srt_path, imported_at, '
      "book_key, audiobook_id) VALUES ('s1', 's1', "
      "'fushi-root://documents/audiobooks/0a1b2c3d', 'fushi-ext:E:/s.srt', 1, '', "
      "'srt:s1')",
    );
    await keeper.runPass();
    expect(await state('audiobooks/0a1b2c3d'), 'live');
    await db.customStatement("DELETE FROM srt_books WHERE uid = 's1'");
    await keeper.runPass();
    expect(
      Directory(p.join(documents, 'audiobooks', '0a1b2c3d')).existsSync(),
      isFalse,
    );
    expect(
      Directory(p.join(documents, 'audiobooks')).listSync(),
      isEmpty,
      reason: '墓碑也删掉了',
    );
    expect(await rows(), isEmpty);
  });

  test('目录与它里面的文件一起待删：目录登记得晚也先处理，没登记的文件跟着目录走', () async {
    const String rel = 'audiobooks/0a1b2c3d/old';
    final File audio = await write(documents, '$rel/a.mp3');
    final File sidecar = await write(documents, '$rel/a.tokens.jsonl');
    await db.customStatement(
      'INSERT INTO srt_books (uid, title, audio_paths_json, srt_path, '
      'imported_at, book_key, audiobook_id) VALUES '
      "('u', 'u', '[\"fushi-root://documents/$rel/a.mp3\"]', "
      "'fushi-ext:E:/s/u.srt', 1, '', 'srt:u')",
    );
    await keeper.runPass();
    expect(await state('$rel/a.mp3'), 'live');
    await db.customStatement("UPDATE srt_books SET audio_paths_json = '[]'");
    // 目录的释放时刻记得比文件晚（两只钟），但早于删文件会刷出来的修改时刻。
    final int released = DateTime.now().millisecondsSinceEpoch;
    await db.customStatement(
      'UPDATE managed_files SET state_since = ?',
      <Object>[released - 1],
    );
    await ManagedFileLedger(
      db,
      _areas,
      schemaVersion: kFushiDbSchemaVersion,
      now: () => released,
    ).discard(
      rootRegistry.toStored(p.join(documents, rel)),
      isDir: true,
      unchanged: () async => true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await keeper.runPass();
    expect(audio.existsSync(), isFalse);
    expect(sidecar.existsSync(), isFalse);
    expect(Directory(p.join(documents, rel)).existsSync(), isFalse);
    expect(await rows(), everyElement(isNot(contains(rel))));
  });

  for (final (String name, String rel) in const <(String, String)>[
    ('更深的子目录里写进新文件', 'deep/er/new.mp3'),
    ('已有文件原地续写', '01.mp3'),
  ]) {
    test('目录释放之后$name：作废待删、不删', () async {
      const String home = 'audiobooks/0a1b2c3d';
      await write(documents, '$home/01.mp3');
      await write(documents, '$home/deep/er/old.mp3');
      await db.customStatement(
        'INSERT INTO srt_books (uid, title, audio_root, srt_path, imported_at, '
        "book_key, audiobook_id) VALUES ('s1', 's1', "
        "'fushi-root://documents/$home', 'fushi-ext:E:/s.srt', 1, '', "
        "'srt:s1')",
      );
      await keeper.runPass();
      await db.customStatement("DELETE FROM srt_books WHERE uid = 's1'");
      final int released = await databaseNow();
      clock = released;
      // 释放之后的写入一定晚于释放时刻；顶层目录自己的修改时刻不变。
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final File fresh = file(documents, '$home/$rel')
        ..writeAsStringSync('newer recording', mode: FileMode.append);
      await keeper.runPass();
      expect(fresh.existsSync(), isTrue);
      expect(await rows(), isEmpty);
    });
  }

  test('整棵树最新的修改时刻：回收器的墓碑不算，别的都算', () async {
    final Directory root = Directory(p.join(tmp.path, 'tree'));
    final DateTime old = DateTime(2020);
    final File inner = File(p.join(root.path, 'a', 'b', 'x.mp3'));
    await inner.create(recursive: true);
    final File tomb = File(
      p.join(root.path, 'gone$kManagedReclaimTombstoneMarker-1', 'y.mp3'),
    );
    await tomb.create(recursive: true);
    await inner.setLastModified(old);
    final int fresh = DateTime(2040).millisecondsSinceEpoch;
    await tomb.setLastModified(DateTime(2040));
    expect(newestModifiedInTreeSync(root.path), lessThan(fresh));
    await inner.setLastModified(DateTime(2040));
    expect(newestModifiedInTreeSync(root.path), fresh);
  });

  test('等写锁期间别的进程写下新目录又删掉属主：照样登记、回收', () async {
    final _LockHookDatabase hooked = _LockHookDatabase();
    addTearDown(hooked.close);
    await db.close();
    db = hooked;
    int? frozen;
    keeper = ManagedFileKeeper(
      db,
      now: () => frozen ?? DateTime.now().millisecondsSinceEpoch,
    );
    await keeper.runPass(); // 存量核对用掉它自己的那次锁。
    Future<void> srt(String uid) => db.customStatement(
      'INSERT INTO srt_books (uid, title, audio_root, srt_path, imported_at, '
      'book_key, audiobook_id) VALUES '
      "(?, ?, ?, 'fushi-ext:E:/s.srt', 1, '', ?)",
      <Object>[uid, uid, 'fushi-root://documents/audiobooks/$uid', 'srt:$uid'],
    );
    // 队列里先有一行，引出一次「取时刻 → 等锁」；等锁时才出现的那一行归下一批。
    await write(documents, 'audiobooks/0a1b2c31/01.mp3');
    await srt('0a1b2c31');
    hooked.beforeLocks.add(() async {
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await write(documents, 'audiobooks/0a1b2c32/01.mp3');
      await srt('0a1b2c32');
      await db.customStatement("DELETE FROM srt_books WHERE uid = '0a1b2c32'");
    });
    await keeper.runPass();
    frozen = DateTime.now().millisecondsSinceEpoch + 60000;
    await keeper.runPass();
    expect(
      Directory(p.join(documents, 'audiobooks', '0a1b2c32')).existsSync(),
      isFalse,
      reason: '不能因为释放时刻取得比目录还早就当成「释放后又写过」作废',
    );
    expect(
      Directory(p.join(documents, 'audiobooks', '0a1b2c31')).existsSync(),
      isTrue,
    );
  });

  group('持写锁的时长', () {
    late _LockHookDatabase hooked;

    Future<void> orphanDirs(int count) async {
      for (int i = 0; i < count; i++) {
        await write(documents, 'audiobooks/0a1b2c3$i/01.mp3');
      }
    }

    setUp(() async {
      await db.close();
      db = hooked = _LockHookDatabase();
      await ManagedFileKeeper(db, now: () => clock).runPass();
    });

    test('回收：一把锁超过时长就放，剩下的下一把接着做，全部收完', () async {
      await orphanDirs(3);
      for (int i = 0; i < 3; i++) {
        await db.customStatement(
          'INSERT INTO managed_files (root_id, rel_path, area_id, is_dir, '
          "state, state_since, created_at) VALUES ('documents', ?, "
          "'audiobooks', 1, 'pending_delete', ?, 1)",
          <Object>['audiobooks/0a1b2c3$i', clock - 1],
        );
      }
      int locksOf = hooked.locks;
      await ManagedFileKeeper(
        db,
        now: () => clock,
        lockBudget: Duration.zero,
      ).runPass();
      locksOf = hooked.locks - locksOf;
      expect(Directory(p.join(documents, 'audiobooks')).listSync(), isEmpty);
      expect(await rows(), isEmpty);
      expect(locksOf, greaterThanOrEqualTo(3), reason: '每个目录一把锁');
    });

    test('对账登记孤儿目录：每个目录一把锁', () async {
      await orphanDirs(3);
      final ManagedFileKeeper later = ManagedFileKeeper(
        db,
        now: () => DateTime.now().millisecondsSinceEpoch + 2 * 3600 * 1000,
      );
      final int before = hooked.locks;
      expect((await later.reconcile()).orphans, 3);
      expect(hooked.locks - before, greaterThanOrEqualTo(3));
    });

    test('已经拿着写锁的事务里交回目录：登记成功，没有第二次等锁', () async {
      final Directory dir = Directory(p.join(documents, 'audiobooks/0a1b2c30'));
      await orphanDirs(1);
      await db.writeLockedTransaction(() async {
        expect(db.holdsWriteLock, isTrue);
        expect(
          await discardIntoManagedReclaim(db, dir.path, isDir: true),
          isTrue,
        );
      });
      expect(db.holdsWriteLock, isFalse);
      await ManagedFileKeeper(db, now: () => clock).runPass();
      expect(dir.existsSync(), isFalse);
    });
  });

  group('回收器自己动目录里的东西不让待删的目录失效（BUG-6972）', () {
    const String dirRel = 'audiobooks/0a1b2c3d';
    const String fileRel = '$dirRel/a.mp3';
    late Directory dir;
    late File sidecar;

    /// 等文件系统的钟走过 [ms]（它的粒度比墙钟粗）：之后落盘的修改时刻一定晚于它。
    void passMs(int ms) {
      final File probe = File(p.join(tmp.path, 'probe'));
      do {
        probe.writeAsStringSync('x');
      } while (probe.lastModifiedSync().millisecondsSinceEpoch <= ms);
    }

    Future<void> pending(String rel, int since, {bool isDir = false}) =>
        db.customStatement(
          'INSERT INTO managed_files (root_id, rel_path, area_id, is_dir, '
          "state, state_since, created_at) VALUES ('documents', ?, "
          "'audiobooks', ?, 'pending_delete', ?, 1)",
          <Object>[rel, if (isDir) 1 else 0, since],
        );

    void expectAllGone() {
      expect(sidecar.existsSync(), isFalse);
      expect(dir.existsSync(), isFalse);
      expect(Directory(p.join(documents, 'audiobooks')).listSync(), isEmpty);
    }

    setUp(() async {
      await write(documents, fileRel);
      sidecar = await write(documents, '$dirRel/a.tokens.jsonl');
      dir = Directory(p.join(documents, dirRel));
    });

    test('目录在这一轮开始之后才释放：里面先释放的文件留给目录，下一轮整个收走', () async {
      final int start = await databaseNow();
      await pending(fileRel, start);
      await pending(dirRel, start + 1, isDir: true);
      passMs(start + 1);
      clock = start; // 这一轮只看到文件。
      await keeper.runPass();
      clock = DateTime.now().millisecondsSinceEpoch + 60000;
      await keeper.runPass();
      expectAllGone();
      await keeper.runPass();
      expect(await rows(), isEmpty);
    });

    for (final (String name, bool nested) in const <(String, bool)>[
      ('目录在选出文件之后、拿到写锁之前交回', false),
      ('目录在里面的子目录改名成墓碑之后、删掉之前交回', true),
    ]) {
      test('$name：照样整个收走', () async {
        final _LockHookDatabase hooked = _LockHookDatabase();
        addTearDown(hooked.close);
        await db.close();
        db = hooked;
        keeper = ManagedFileKeeper(db, now: () => clock);
        await keeper.runPass(); // 存量核对用掉它自己的那次锁。
        if (nested) await write(documents, '$dirRel/old/b.mp3');
        await pending(nested ? '$dirRel/old' : fileRel, clock, isDir: nested);
        Future<void> discardDir() async {
          final int released = DateTime.now().millisecondsSinceEpoch;
          expect(
            await discardIntoManagedReclaim(db, dir.path, isDir: true),
            isTrue,
          );
          passMs(released + 1);
        }

        hooked.beforeLocks.addAll(<Future<void> Function()?>[
          if (nested) null,
          discardDir,
        ]);
        await keeper.runPass();
        expect(hooked.beforeLocks, isEmpty, reason: '前提：交回真的插在这一步');
        await keeper.runPass();
        expectAllGone();
        await keeper.runPass();
        expect(await rows(), isEmpty);
      });
    }

    test('目录上一轮改名失败、里面又有文件释放：先收目录，不先删文件', () async {
      await pending(dirRel, clock, isDir: true);
      // 墓碑名已被一个不空的目录占着：改名失败，目录留在待删。
      final File blocker = await write(
        documents,
        '$dirRel$kManagedReclaimTombstoneMarker$clock/x',
      );
      await keeper.runPass();
      expect(dir.existsSync(), isTrue, reason: '前提：这一轮没收成');
      expect(await state(dirRel), 'pending_delete');
      await blocker.parent.delete(recursive: true);

      final int since = await databaseNow();
      await db.customStatement(
        'UPDATE managed_files SET state_since = ?',
        <Object>[since],
      );
      passMs(since);
      await pending(fileRel, since);
      await pending('audiobooks/1a1b2c3d', since, isDir: true); // 新的回收工作。
      clock += 1000;
      await keeper.runPass();
      expectAllGone();
    });

    test('释放之后真有新内容写进目录：照旧作废，不删', () async {
      final int since = await databaseNow();
      await pending(dirRel, since, isDir: true);
      await pending(fileRel, since);
      passMs(since);
      final File fresh = await write(documents, '$dirRel/new.mp3');
      await keeper.runPass();
      await keeper.runPass();
      expect(fresh.existsSync(), isTrue);
      expect(sidecar.existsSync(), isTrue);
      expect(await rows(), isEmpty);
    });

    group('决定交回 / 判成孤儿之后、拿到写锁之前目录又变了', () {
      late _LockHookDatabase hooked;

      setUp(() async {
        await db.close();
        db = hooked = _LockHookDatabase();
        keeper = ManagedFileKeeper(db, now: () => clock);
        await keeper.runPass(); // 存量核对用掉它自己的那次锁。
      });

      for (final (String name, String rel) in const <(String, String)>[
        ('目录里', 'new.mp3'),
        ('更深的子目录里', 'deep/er/new.mp3'),
      ]) {
        test('$name写进了新内容：不登记、不删', () async {
          hooked.beforeLocks.add(() => write(documents, '$dirRel/$rel'));
          expect(
            await discardIntoManagedReclaim(db, dir.path, isDir: true),
            isTrue,
            reason: '调用方不能因此自己动手删',
          );
          expect(hooked.beforeLocks, isEmpty);
          await keeper.runPass();
          expect(file(documents, '$dirRel/$rel').existsSync(), isTrue);
          expect(sidecar.existsSync(), isTrue);
          expect(await rows(), isEmpty);
        });
      }

      test('只是少了东西（回收器在锁里删的）：照样登记、收走', () async {
        hooked.beforeLocks.add(() => file(documents, fileRel).delete());
        await discardIntoManagedReclaim(db, dir.path, isDir: true);
        await keeper.runPass();
        expectAllGone();
      });

      test('交回单个文件，等锁时被同名覆盖：不删', () async {
        final File target = file(documents, fileRel);
        hooked.beforeLocks.add(() => target.writeAsString('another recording'));
        await discardIntoManagedReclaim(db, target.path, isDir: false);
        await keeper.runPass();
        expect(target.existsSync(), isTrue);
      });

      test('对账判成孤儿的目录与图片又被写：这一轮不收', () async {
        final File cover = await write(support, 'video_covers/lost.jpg');
        clock = DateTime.now().millisecondsSinceEpoch + 2 * 3600 * 1000;
        int sweeps = 0;
        final ManagedFileKeeper later = ManagedFileKeeper(
          db,
          now: () => clock,
          replacedLibraryAt: () async {
            // 扫描从这里开始；之后第一把锁登记图片，第二把登记目录。
            if (sweeps++ == 0) {
              final DateTime at = DateTime.now().add(
                const Duration(seconds: 5),
              );
              hooked.beforeLocks.addAll(<Future<void> Function()?>[
                () => cover.setLastModified(at),
                () => write(documents, '$dirRel/deep/new.mp3'),
              ]);
            }
            return null;
          },
        );
        addTearDown(later.stop);
        expect((await later.reconcile()).orphans, 0);
        expect(hooked.beforeLocks, isEmpty, reason: '前提：都插在登记之前');
        expect(cover.existsSync(), isTrue);
        expect(sidecar.existsSync(), isTrue);
        expect(await rows(), isEmpty);
        // 没人再动它们：下一轮照收。
        expect((await later.reconcile()).orphans, 2);
        expect(cover.existsSync(), isFalse);
        expect(dir.existsSync(), isFalse);
      });
    });

    group('别的连接正持写锁（文件库、WAL、两条连接）', () {
      late String path;

      setUp(() async {
        await db.close();
        path = p.join(tmp.path, 'fushi.db');
        db = FushiDatabase.atFile(path);
        keeper = ManagedFileKeeper(db, now: () => clock);
        await keeper.runPass();
      });

      /// 另一条连接拿着写锁，400 ms 后提交。锁已拿到才返回。
      Future<void> Function() holdWriteLock() {
        final raw.Database outsider = raw.sqlite3.open(path)
          ..execute('BEGIN IMMEDIATE');
        final Future<void> released = Future<void>.delayed(
          const Duration(milliseconds: 400),
          () {
            outsider
              ..execute('COMMIT')
              ..close();
          },
        );
        return () => released;
      }

      test('交回目录：等到锁再入账，不抛 database is locked', () async {
        final Future<void> Function() released = holdWriteLock();
        expect(
          await discardIntoManagedReclaim(db, dir.path, isDir: true),
          isTrue,
        );
        await released();
        expect(await state(dirRel), 'pending_delete');
        await keeper.runPass();
        expectAllGone();
      });

      test('排空待分类队列、按属主行重建引用：同样等锁', () async {
        await db.customStatement(
          'INSERT INTO srt_books (uid, title, audio_root, srt_path, '
          "imported_at, book_key) VALUES ('s1', 's1', "
          "'fushi-root://documents/$dirRel', 'fushi-ext:E:/s.srt', 1, '')",
        );
        Future<void> Function() released = holdWriteLock();
        expect(await keeper.ledger.drainIntake(), greaterThan(0));
        await released();
        expect(await state(dirRel), 'live');

        await db.customStatement('DELETE FROM managed_file_refs');
        released = holdWriteLock();
        await keeper.ledger.syncOwners(ManagedFileOwnerKind.srtBook);
        await released();
        expect(await state(dirRel), 'live');
      });
    });

    test('交回的释放时刻在拿到写锁之后取：等锁期间回收器删子项不算「释放后写过」', () async {
      final _LockHookDatabase hooked = _LockHookDatabase();
      addTearDown(hooked.close);
      int now = 1000;
      final ManagedFileLedger ledger = ManagedFileLedger(
        hooked,
        _areas,
        schemaVersion: kFushiDbSchemaVersion,
        now: () => now,
      );
      await ledger.drainIntake();
      hooked.beforeLocks.add(() async => now = 2000);
      await ledger.discard(
        rootRegistry.toStored(dir.path),
        isDir: true,
        unchanged: () async => true,
      );
      expect(
        (await hooked
                .customSelect('SELECT state_since AS s FROM managed_files')
                .getSingle())
            .read<int>('s'),
        2000,
      );
    });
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
    Future<Map<String, int?>> usage() async => <String, int?>{
      for (final ManagedUsageEntry e in await keeper.ledger.usageEntries())
        e.key.rel: e.bytes,
    };
    expect(await usage(), <String, int?>{
      'video_covers/a.jpg': 'video_covers/a.jpg'.length,
    }, reason: 'gone.jpg 不在盘上，不占空间');

    // 文件型：测过之后在 Fushi 之外被覆盖写成别的大小（属主行没动），低频对账全量重量时
    // 账本字节跟上。
    await file(support, 'video_covers/a.jpg').writeAsString('y' * 300);
    await keeper.reconcile();
    expect(await usage(), <String, int?>{'video_covers/a.jpg': 300});
    // 不在盘上：置 missing 并清掉字节；重新出现时重测。
    await file(support, 'video_covers/a.jpg').delete();
    await keeper.reconcile();
    expect(await usage(), isEmpty);
    await write(support, 'video_covers/a.jpg');
    await keeper.reconcile();
    expect(await usage(), <String, int?>{
      'video_covers/a.jpg': 'video_covers/a.jpg'.length,
    });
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
          "'epub_books', 'pending_delete', 1, 1)",
          <Object>['fushi_books/x$i'],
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
    await write(documents, 'fushi_books/b1.fushi-reclaim-5/ch1.xhtml');
    await write(documents, 'fushi_books/b2/ch1.xhtml');
    await write(documents, 'audiobooks/s1.fushi-reclaim-5/01.mp3');
    final ManagedReconcileReport report = await sweeper.reconcile();
    expect(report.orphans, 2);
    expect(
      Directory(
        p.join(documents, 'fushi_books', 'b1.fushi-reclaim-5'),
      ).existsSync(),
      isFalse,
    );
    expect(
      Directory(
        p.join(documents, 'audiobooks', 's1.fushi-reclaim-5'),
      ).existsSync(),
      isFalse,
    );
    expect(
      Directory(p.join(documents, 'fushi_books', 'b2')).existsSync(),
      isTrue,
      reason: '没登记的书目录不当孤儿（孤儿书找回列给用户）',
    );
    await sweeper.stop();
  });

  group('游戏封面（换封面的写口不删旧图）', () {
    Future<void> game(String id) => db.upsertGalgame(
      GalgamesCompanion.insert(
        id: id,
        name: id,
        exePath: null,
        workdir: null,
        addedAt: 1,
      ),
    );

    StoredPath cover(String rel) =>
        StoredPath.inRoot(StorageRootId.documents, rel);

    test('换扩展名：指针改写释放旧图，由回收器删；新图留着', () async {
      final File oldCover = await write(documents, 'game_covers/g1.jpg');
      await game('g1');
      await db.setGalgameCover(
        'g1',
        path: cover('game_covers/g1.jpg'),
        origin: GalgameCoverOrigin.userFile,
      );
      await keeper.runPass();
      expect(await state('game_covers/g1.jpg'), 'live');

      // 写口只落新图（galgame_cover_resolver 不再先删旧图），再成对改写指针。
      final File newCover = await write(documents, 'game_covers/g1.png');
      await db.setGalgameCover(
        'g1',
        path: cover('game_covers/g1.png'),
        origin: GalgameCoverOrigin.userFile,
      );
      await keeper.runPass();

      expect(oldCover.existsSync(), isFalse);
      expect(await state('game_covers/g1.jpg'), isNull);
      expect(newCover.existsSync(), isTrue);
      expect(await state('game_covers/g1.png'), 'live');
    });

    test('落盘后指针没写成的新图没人引用：对账扫描当孤儿收走，指着的不动', () async {
      final ManagedFileKeeper sweeper = ManagedFileKeeper(
        db,
        now: () => clock,
        orphanMinAge: Duration.zero,
      );
      final File kept = await write(documents, 'game_covers/g2.png');
      await game('g2');
      await db.setGalgameCover(
        'g2',
        path: cover('game_covers/g2.png'),
        origin: GalgameCoverOrigin.exeIcon,
      );
      final File orphan = await write(documents, 'game_covers/g3.png');
      final ManagedReconcileReport report = await sweeper.reconcile();
      expect(report.orphans, 1);
      expect(orphan.existsSync(), isFalse);
      expect(kept.existsSync(), isTrue);
      await sweeper.stop();
    });
  });

  group('有声书持久目录（BUG-5825）', () {
    String home(String key) => 'audiobooks/${audiobookPersistDirName(key)}';

    Future<void> srt(String uid, {String? audioPaths}) => db.customStatement(
      'INSERT INTO srt_books (uid, title, audio_paths_json, srt_path, '
      "imported_at, book_key) VALUES (?, ?, ?, 'fushi-ext:E:/s.srt', 1, '')",
      <Object?>[uid, uid, audioPaths],
    );

    test('删书：按书键派生登记的持久目录由回收器整目录删（没有别的删除者）', () async {
      final File audio = await write(documents, '${home('u1')}/01.mp3');
      final File manifest = await write(documents, '${home('u1')}/c1.json');
      await srt(
        'u1',
        audioPaths: '["fushi-root://documents/${home('u1')}/01.mp3"]',
      );
      await keeper.runPass();
      expect(await state(home('u1')), 'live');
      expect(await state('${home('u1')}/01.mp3'), 'live');

      await db.customStatement("DELETE FROM srt_books WHERE uid = 'u1'");
      await keeper.runPass();
      expect(audio.existsSync(), isFalse);
      expect(manifest.existsSync(), isFalse, reason: '没登记的副产物随目录一起删');
      expect(Directory(p.join(documents, home('u1'))).existsSync(), isFalse);
      expect(await rows(), isEmpty);
    });

    group('派生出来恰好是纯数字名的持久目录（BUG-6970）', () {
      // 约 2.3% 的书键派生成 8 位纯数字，与用户按日期命名的目录长得一样。
      final String key = Iterable<int>.generate(100000)
          .map((int i) => 'srtbook_$i')
          .firstWhere(
            (String k) =>
                RegExp(r'^[0-9]{8}$').hasMatch(audiobookPersistDirName(k)),
          );

      test('导入失败交回、回收器还没跑过第一轮：照样删掉', () async {
        final File left = await write(documents, '${home(key)}/a.srt');
        expect(
          await discardIntoManagedReclaim(db, left.parent.path, isDir: true),
          isTrue,
        );
        await keeper.runPass();
        expect(left.parent.existsSync(), isFalse);
        expect(await rows(), isEmpty);
      });

      test('删书之后进程就退出：下次启动的第一轮照样收', () async {
        final File audio = await write(documents, '${home(key)}/01.mp3');
        await srt(key);
        await keeper.runPass();
        expect(await state(home(key)), 'live');
        await db.customStatement('DELETE FROM srt_books');
        final ManagedFileKeeper restarted = ManagedFileKeeper(
          db,
          now: () => clock,
        );
        addTearDown(restarted.stop);
        await restarted.runPass();
        expect(audio.parent.existsSync(), isFalse);
        expect(await rows(), isEmpty);
      });

      test('旧版登记的用户同形目录已经待删：交回别的目录先触发核对，也只清账本行', () async {
        final File original = await write(
          documents,
          'audiobooks/20240315/01.mp3',
        );
        await db.customStatement(
          'INSERT INTO managed_files (root_id, rel_path, area_id, is_dir, '
          "state, state_since, created_at) VALUES ('documents', "
          "'audiobooks/20240315', 'audiobooks', 1, 'pending_delete', ?, 1)",
          <Object>[clock],
        );
        final File left = await write(documents, '${home(key)}/a.srt');
        await discardIntoManagedReclaim(db, left.parent.path, isDir: true);
        await keeper.runPass();
        expect(original.existsSync(), isTrue);
        expect(left.parent.existsSync(), isFalse);
        expect(await rows(), isEmpty);
      });
    });

    test('对账：没登记的持久目录与同步版本目录交给回收器；在册的、证明不了归属的、暂存的、刚写的留着', () async {
      // 账本时钟比墙钟晚两天：此刻写下的都已过了孤儿最小年龄（一小时）。
      final int future = DateTime.now().millisecondsSinceEpoch + 2 * 86400000;
      final ManagedFileKeeper sweeper = ManagedFileKeeper(
        db,
        now: () => future,
      );
      addTearDown(sweeper.stop);
      // 导入失败没落库的持久目录 / 被同名覆盖作废后再没人认领的目录、散文件。
      final File orphan = await write(documents, '${home('orphan')}/01.mp3');
      final File deadRevision = await write(
        documents,
        'audiobooks/Plain Title/rev-hmrw3k9x2a-1/01.mp3',
      );
      final File plain = await write(documents, 'audiobooks/My Folder/01.mp3');
      final File stray = await write(documents, 'audiobooks/stray.mp3');
      // 在册：持久目录（按键派生）、同步来的明文目录（目录本身没登记，里面的音频登记了）。
      await write(documents, '${home('keep')}/01.mp3');
      await srt('keep');
      await write(documents, 'audiobooks/Plain Title/01.mp3');
      await srt(
        'plain',
        audioPaths: '["fushi-root://documents/audiobooks/Plain Title/01.mp3"]',
      );
      // 导入暂存，与正在慢慢写的目录（里面的文件比孤儿最小年龄新）。
      await write(documents, 'audiobooks/.staging/x.part');
      final File importing = await write(
        documents,
        '${home('importing')}/sub/01.mp3',
        modified: DateTime.fromMillisecondsSinceEpoch(future),
      );

      final ManagedReconcileReport report = await sweeper.reconcile();
      expect(report.orphans, 2);
      expect(orphan.parent.existsSync(), isFalse);
      expect(deadRevision.parent.existsSync(), isFalse);
      expect(plain.existsSync(), isTrue, reason: '证明不了是 Fushi 建的');
      expect(stray.existsSync(), isTrue, reason: '证明不了是 Fushi 建的');
      expect(Directory(p.join(documents, home('keep'))).existsSync(), isTrue);
      expect(
        Directory(p.join(documents, 'audiobooks', 'Plain Title')).existsSync(),
        isTrue,
      );
      expect(
        Directory(p.join(documents, 'audiobooks', '.staging')).existsSync(),
        isTrue,
      );
      expect(importing.existsSync(), isTrue, reason: '按整棵树最新的修改时间判年龄');
    });

    /// 换上另一种布局的根表：[shared] = documents 根是用户的「文档」（桌面老安装），
    /// [server] = 无头服务端（登记了 hostData）。
    void registerLayout({bool shared = false, bool server = false}) =>
        rootRegistry.registerRoots(
          StorageRootTable(
            <StorageRootId, String>{
              StorageRootId.support: support,
              StorageRootId.documents: documents,
              if (server) StorageRootId.hostData: p.join(tmp.path, 'host'),
            },
            scopes: <StorageRootId, Set<String>>{
              if (shared)
                StorageRootId.documents: <String>{'audiobooks', 'game_covers'},
            },
            managedAreas: _areas,
          ),
        );

    Future<int> audiobookSource(String path) => db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'mine',
        mediaKind: 'audiobook',
        transport: const Value<String>('local'),
        rootPath: path,
        createdAt: 1,
      ),
    );

    /// 时钟晚两天的回收器：此刻写下的都已过了孤儿最小年龄。
    ManagedFileKeeper laterKeeper({
      Future<DateTime?> Function()? replacedLibraryAt,
    }) {
      final int future = DateTime.now().millisecondsSinceEpoch + 2 * 86400000;
      final ManagedFileKeeper later = ManagedFileKeeper(
        db,
        now: () => future,
        replacedLibraryAt: replacedLibraryAt,
      );
      addTearDown(later.stop);
      return later;
    }

    test('根与用户共享（桌面老安装的 documents 就是用户的「文档」）：只收派生持久目录，用户自己的不碰', () async {
      registerLayout(shared: true);
      final File users = await write(documents, 'audiobooks/My Book/01.mp3');
      final File dated = await write(documents, 'audiobooks/20240315/01.mp3');
      final File loose = await write(documents, 'audiobooks/loose.m4b');
      final File orphan = await write(documents, '${home('gone')}/01.mp3');
      final File tomb = await write(
        documents,
        'audiobooks/12345678${kManagedReclaimTombstoneMarker}1000/01.mp3',
      );
      final File picture = await write(documents, 'game_covers/holiday.jpg');
      final File cover = await write(
        documents,
        'game_covers/1764000000000000.jpg',
      );

      final ManagedReconcileReport report = await laterKeeper().reconcile();
      expect(users.existsSync(), isTrue);
      expect(dated.existsSync(), isTrue, reason: '按日期命名的目录也是 8 位数字，不是证明');
      expect(loose.existsSync(), isTrue);
      expect(picture.existsSync(), isTrue, reason: '不是游戏 id 命名的图片');
      expect(orphan.existsSync(), isFalse, reason: 'Fushi 自己的孤儿照收');
      expect(tomb.existsSync(), isFalse, reason: '墓碑是回收器自己改的名');
      expect(cover.existsSync(), isFalse, reason: '没人引用的游戏封面照收');
      expect(report.orphans, 3);
    });

    for (final bool shared in <bool>[true, false]) {
      group('用户的原件（${shared ? '根与用户共享' : '专属根'}）', () {
        setUp(() => registerLayout(shared: shared));

        const List<String> userFiles = <String>[
          'audiobooks/My Book/01.mp3',
          'audiobooks/20240315/01.mp3',
        ];

        test('按引用导入后删书：原件不登记、不删；复制进来的照收', () async {
          final List<File> originals = <File>[
            for (final String rel in userFiles) await write(documents, rel),
          ];
          final File copied = await write(documents, '${home('ref')}/s.srt');
          await srt(
            'ref',
            audioPaths: jsonEncode(<String>[
              for (final String rel in userFiles) 'fushi-root://documents/$rel',
            ]),
          );
          await keeper.runPass();
          expect(await rows(), <String>['${home('ref')}:live']);

          await db.customStatement("DELETE FROM srt_books WHERE uid = 'ref'");
          await keeper.runPass();
          await laterKeeper().reconcile();
          expect(<bool>[
            for (final File f in originals) f.existsSync(),
          ], everyElement(isTrue));
          expect(copied.existsSync(), isFalse);
          expect(await rows(), isEmpty);
        });

        test('旧版已登记的原件（书还在 / 已经待删）：只清账本行，不删', () async {
          final List<File> originals = <File>[
            for (final String rel in <String>[
              ...userFiles,
              'audiobooks/Pending/01.mp3',
            ])
              await write(documents, rel),
          ];
          final File copied = await write(documents, '${home('old')}/s.srt');
          await srt(
            'old',
            audioPaths: jsonEncode(<String>[
              for (final String rel in userFiles) 'fushi-root://documents/$rel',
            ]),
          );
          await db.customStatement('DELETE FROM managed_file_intake');
          for (final (String rel, String state, int isDir)
              in <(String, String, int)>[
                for (final String rel in userFiles) (rel, 'live', 0),
                ('audiobooks/My Book', 'live', 1),
                ('audiobooks/20240315', 'live', 1),
                ('audiobooks/Pending/01.mp3', 'pending_delete', 0),
                ('audiobooks/Pending', 'pending_delete', 1),
                (home('old'), 'live', 1),
              ]) {
            await db.customStatement(
              'INSERT INTO managed_files (root_id, rel_path, area_id, is_dir, '
              "state, state_since, created_at) VALUES ('documents', ?, "
              "'audiobooks', ?, ?, ?, 1)",
              <Object>[rel, isDir, state, clock],
            );
            if (state != 'live') continue;
            await db.customStatement(
              'INSERT INTO managed_file_refs (root_id, rel_path, owner_kind, '
              "owner_id, created_at) VALUES ('documents', ?, ?, '1', 1)",
              <Object>[
                rel,
                if (rel == home('old')) 'srt_book_persist_dir' else 'srt_book',
              ],
            );
          }
          // 删书赶在第一次回收之前：引用由触发器释放，原件此刻全是待删。
          await db.customStatement("DELETE FROM srt_books WHERE uid = 'old'");
          await laterKeeper().reconcile();
          expect(<bool>[
            for (final File f in originals) f.existsSync(),
          ], everyElement(isTrue));
          expect(copied.existsSync(), isFalse);
          expect(await rows(), isEmpty);
        });

        test('回收前复核：账本里混进来的原件也只删账本行', () async {
          final File original = await write(documents, userFiles.first);
          await keeper.runPass(); // 存量已整理过。
          await db.customStatement(
            'INSERT INTO managed_files (root_id, rel_path, area_id, is_dir, '
            "state, state_since, created_at) VALUES ('documents', ?, "
            "'audiobooks', 0, 'pending_delete', ?, 1)",
            <Object>[userFiles.first, clock],
          );
          await keeper.runPass();
          expect(original.existsSync(), isTrue);
          expect(await rows(), isEmpty);
        });

        test('旧目录模式记下的用户文件夹（audio_root）：删书不删文件夹', () async {
          final File original = await write(documents, userFiles.first);
          await srt('folder');
          await db.customStatement(
            'UPDATE srt_books SET audio_root = '
            "'fushi-root://documents/audiobooks/My Book', srt_path = "
            "'fushi-root://documents/audiobooks/My Book/a.srt'",
          );
          await keeper.runPass();
          await db.customStatement('DELETE FROM srt_books');
          await keeper.runPass();
          await laterKeeper().reconcile();
          expect(original.existsSync(), isTrue);
        });

        test('这个文件夹登记成来源、扫进书、再删来源、再删书：原件一直在', () async {
          final File original = await write(documents, userFiles.first);
          final File unimported = await write(
            documents,
            'audiobooks/Audio Only/01.mp3',
          );
          final File orphan = await write(documents, '${home('gone')}/1.mp3');
          await srt(
            'src',
            audioPaths: '["fushi-root://documents/${userFiles.first}"]',
          );
          final int id = await audiobookSource(p.join(documents, 'audiobooks'));
          expect(
            (await db
                    .customSelect('SELECT audio_paths_json AS j FROM srt_books')
                    .getSingle())
                .read<String>('j'),
            '["fushi-src://$id/My Book/01.mp3"]',
            reason: '用户自己的文件照常归来源',
          );
          await laterKeeper().reconcile();
          expect(unimported.existsSync(), isTrue, reason: '来源里没入库的也是用户的');
          expect(orphan.existsSync(), isFalse, reason: 'Fushi 自己的孤儿照收');

          await db.deleteMediaSource(id);
          await keeper.runPass();
          await db.customStatement('DELETE FROM srt_books');
          await keeper.runPass();
          await laterKeeper().reconcile();
          expect(original.existsSync(), isTrue);
          expect(unimported.existsSync(), isTrue);
        });

        test('调用方交来的路径证明不了归属：留着，并告诉调用方已处理（不让它自己删）', () async {
          final File original = await write(documents, userFiles.first);
          expect(
            await discardIntoManagedReclaim(db, original.path, isDir: false),
            isTrue,
          );
          // 登记成来源后写法变成 fushi-src，结论不变；Fushi 自己的照样交得进去。
          final int id = await audiobookSource(p.join(documents, 'audiobooks'));
          rootRegistry.registerDatabaseRoots(
            DatabaseDefinedRoots(
              sources: <int, String>{id: p.join(documents, 'audiobooks')},
            ),
          );
          final File revision = await write(
            documents,
            'audiobooks/My Book/rev-hmrw3k9x2a-1/01.mp3',
          );
          expect(
            await discardIntoManagedReclaim(db, original.path, isDir: false),
            isTrue,
          );
          expect(
            await discardIntoManagedReclaim(
              db,
              revision.parent.path,
              isDir: true,
            ),
            isTrue,
          );
          await keeper.runPass();
          expect(original.existsSync(), isTrue);
          expect(revision.parent.existsSync(), isFalse);
        });
      });
    }

    test('同步安装的书：删书整个版本目录一起收；书目录里有用户的文件就留着书目录', () async {
      Future<void> synced(String uid) async {
        await write(documents, 'audiobooks/$uid/rev-hmrw3k9x2a-1/01.mp3');
        await write(documents, 'audiobooks/$uid/rev-hmrw3k9x2a-1/a.srt');
        await write(
          documents,
          'audiobooks/$uid/rev-hmrw3k9x2a-1/a.tokens.jsonl',
        );
        await srt(
          uid,
          audioPaths:
              '["fushi-root://documents/audiobooks/$uid/rev-hmrw3k9x2a-1/01.mp3"]',
        );
        await db.customStatement(
          'UPDATE srt_books SET audio_root = ?, srt_path = ? WHERE uid = ?',
          <Object>[
            'fushi-root://documents/audiobooks/$uid',
            'fushi-root://documents/audiobooks/$uid/rev-hmrw3k9x2a-1/a.srt',
            uid,
          ],
        );
      }

      await synced('Alone');
      await synced('Mixed');
      final File users = await write(documents, 'audiobooks/Mixed/mine.txt');
      await keeper.runPass();
      expect(await state('audiobooks/Alone/rev-hmrw3k9x2a-1'), 'live');
      expect(await state('audiobooks/Alone'), isNull);

      // 只清封面这类改值会让触发器误放目录键：核对后复活并接回属主，删书时照样收。
      await db.customStatement("UPDATE srt_books SET cover_path = 'x:y'");
      await db.customStatement('UPDATE srt_books SET cover_path = NULL');
      await keeper.runPass();
      expect(await state('audiobooks/Alone/rev-hmrw3k9x2a-1'), 'live');

      await db.customStatement('DELETE FROM srt_books');
      await keeper.runPass();
      expect(
        Directory(p.join(documents, 'audiobooks', 'Alone')).existsSync(),
        isFalse,
        reason: '没登记的逐词时间文件随目录走，空了的书目录也收掉',
      );
      expect(users.existsSync(), isTrue);
      expect(users.parent.listSync(), hasLength(1));
      expect(await rows(), isEmpty);
    });

    test('早期同步平铺在书名目录里的书：没有目录模式的宿主（服务端）照收，落在来源里的不收', () async {
      registerLayout(server: true);
      Future<File> flat(String uid) async {
        final File audio = await write(documents, 'audiobooks/$uid/01.mp3');
        await srt(
          uid,
          audioPaths: '["fushi-root://documents/audiobooks/$uid/01.mp3"]',
        );
        await db.customStatement(
          'UPDATE srt_books SET audio_root = ? WHERE uid = ?',
          <Object>['fushi-root://documents/audiobooks/$uid', uid],
        );
        return audio;
      }

      final File flatSync = await flat('Flat');
      // 来源扫描按引用登记的文件没有 audio_root：服务端也不认。
      final File scanned = await write(documents, 'audiobooks/Scan/01.mp3');
      await srt(
        'Scan',
        audioPaths: '["fushi-root://documents/audiobooks/Scan/01.mp3"]',
      );
      final File inSource = await flat('Source');
      await audiobookSource(p.join(documents, 'audiobooks', 'Source'));
      await keeper.runPass();
      await db.customStatement('DELETE FROM srt_books');
      await keeper.runPass();
      expect(flatSync.parent.existsSync(), isFalse);
      expect(scanned.existsSync(), isTrue);
      expect(inSource.existsSync(), isTrue);
    });

    test('整库替换之前就在的目录留着（撤销替换要靠它），之后写下的孤儿照收', () async {
      // 不改目录的修改时刻（Windows 上 Dart 改不了），改注入的替换时刻。
      final File kept = await write(documents, '${home('before')}/01.mp3');
      final DateTime written = DateTime.now();
      DateTime? replaced = written.add(const Duration(minutes: 1));
      final ManagedFileKeeper sweeper = laterKeeper(
        replacedLibraryAt: () async => replaced,
      );
      await sweeper.reconcile();
      expect(kept.existsSync(), isTrue, reason: '替换之前就在盘上');

      replaced = written.subtract(const Duration(minutes: 1));
      await sweeper.reconcile();
      expect(kept.existsSync(), isFalse, reason: '替换之后写下的孤儿');

      // 替换前的库不再保留：照常收。
      final File later = await write(documents, '${home('after')}/01.mp3');
      replaced = null;
      await sweeper.reconcile();
      expect(later.existsSync(), isFalse);
    });

    test('把持久目录所在文件夹登记成来源：文件仍归 Fushi，不释放、不删', () async {
      final File audio = await write(documents, '${home('u3')}/01.mp3');
      await srt(
        'u3',
        audioPaths: '["fushi-root://documents/${home('u3')}/01.mp3"]',
      );
      await keeper.runPass();
      await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'mine',
          mediaKind: 'audiobook',
          transport: const Value<String>('local'),
          rootPath: p.join(documents, 'audiobooks'),
          createdAt: 1,
        ),
      );
      await keeper.runPass();
      await keeper.reconcile();
      expect(audio.existsSync(), isTrue);
      expect(await state('${home('u3')}/01.mp3'), 'live');
    });

    test('权威核对认同一位置的别的写法：fushi-src 指着的待删文件复活', () async {
      final File audio = await write(documents, 'audiobooks/Src Book/01.mp3');
      final int id = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'mine',
          mediaKind: 'audiobook',
          transport: const Value<String>('local'),
          rootPath: p.join(documents, 'audiobooks'),
          createdAt: 1,
        ),
      );
      await srt('src', audioPaths: '["fushi-src://$id/Src Book/01.mp3"]');
      const ManagedFileKey key = ManagedFileKey(
        StorageRootId.documents,
        'audiobooks/Src Book',
      );
      expect(
        await keeper.ledger.referencedAnywhere(<(ManagedFileKey, bool)>[
          (key, true),
        ]),
        <ManagedFileKey>{key},
      );
      await keeper.ledger.adoptOrphans(
        <(ManagedFileKey, String)>[(key, 'audiobooks')],
        isDir: true,
        unchanged: (ManagedFileKey _) async => true,
      );
      await keeper.runPass();
      expect(audio.existsSync(), isTrue);
    });

    test('存储页的账本快照：待测条目经 requestMeasure 唤醒一轮测量补上字节（BUG-5818）', () async {
      final ManagedFileKeeper live = ManagedFileKeeper(
        db,
        firstReconcileAfter: const Duration(hours: 1),
      );
      addTearDown(live.stop);
      live.start();
      final File audio = await write(documents, '${home('m1')}/01.mp3');
      await srt('m1');
      await live.runPass();

      final StorageLedgerView before = await live.storageView();
      final StorageLedgerEntry entry = before.entries.single;
      expect(
        p.normalize(entry.path),
        p.normalize(p.join(documents, home('m1'))),
      );
      expect(entry.bytes, isNull, reason: '登记后还没测过');
      expect(entry.owners, <ManagedFileOwner>{
        (kind: ManagedFileOwnerKind.srtBookPersistDir, id: '1'),
      });

      expect(await before.requestMeasure(), isTrue, reason: '补了字节 = 改了账本');
      final StorageLedgerView after = await live.storageView();
      expect(after.entries.single.bytes, audio.lengthSync());
      expect(
        await after.requestMeasure(),
        isFalse,
        reason: '盘上没变：这一轮不写库（页面不会因此再重读）',
      );
    });

    test('字节沿用到属主行变动为止：存储页打开只补量待测的，属主行一写才重量（BUG-5818 复审）', () async {
      final ManagedFileKeeper live = ManagedFileKeeper(
        db,
        firstReconcileAfter: const Duration(hours: 1),
      );
      addTearDown(live.stop);
      live.start();
      final File first = await write(documents, '${home('g1')}/01.mp3');
      await srt('g1');
      await live.runPass();
      await live.requestMeasure();
      Future<int?> bytes() async =>
          (await live.storageView()).entries.single.bytes;
      expect(await bytes(), first.lengthSync());

      // 盘上变了但属主行没写：存储页打开不重新走盘（不整账本重量），账本字节沿用。
      final File second = await write(documents, '${home('g1')}/sub/02.mp3');
      expect(await live.requestMeasure(), isFalse, reason: '没有待测条目，不走盘');
      expect(await bytes(), first.lengthSync());

      // 重新制作 / 换音频以写属主行收尾：触发器清成待测，下一次打开补量。
      await db.customStatement(
        "UPDATE srt_books SET title = 'redone' WHERE uid = 'g1'",
      );
      expect(await bytes(), isNull, reason: '待测：存储页显示「测量中」');
      expect(await live.requestMeasure(), isTrue);
      expect(await bytes(), first.lengthSync() + second.lengthSync());

      // 变小同理。
      await first.delete();
      await db.customStatement(
        "UPDATE srt_books SET title = 'trimmed' WHERE uid = 'g1'",
      );
      expect(await live.requestMeasure(), isTrue);
      expect(await bytes(), second.lengthSync());

      // Fushi 之外的改动由低频对账（全量重量）兜底。
      await second.writeAsString('x' * 100);
      await live.reconcile();
      expect(await bytes(), 100);
    });

    test('测量与回收并发（测量不占串行锁）：量到一半被删的书不写回、照删，其余照常补上', () async {
      final ManagedFileKeeper live = ManagedFileKeeper(
        db,
        firstReconcileAfter: const Duration(hours: 1),
      );
      addTearDown(live.stop);
      live.start();
      for (int i = 0; i < 3; i++) {
        await write(documents, '${home('m$i')}/01.mp3');
        await srt('m$i');
      }
      await live.runPass();
      final Future<bool> measuring = live.requestMeasure();
      await db.customStatement("DELETE FROM srt_books WHERE uid = 'm0'");
      await live.runPass();
      expect(
        Directory(p.join(documents, home('m0'))).existsSync(),
        isFalse,
        reason: '回收照常删',
      );
      expect(await measuring, isTrue);
      expect(
        (await live.storageView()).entries.map(
          (StorageLedgerEntry e) => e.bytes,
        ),
        everyElement(isNotNull),
      );
    });

    test(
      '换音频写库之后才删旧音频：同步原语收尾时让持久目录字节失效，写库后量出的含旧音频的字节不留（BUG-5818 第三轮复审）',
      () async {
        final ManagedFileKeeper live = ManagedFileKeeper(
          db,
          firstReconcileAfter: const Duration(hours: 1),
        );
        addTearDown(live.stop);
        live.start();
        AudiobookStorage.documentsRootResolver = () async =>
            Directory(documents);
        addTearDown(() => AudiobookStorage.documentsRootResolver = null);
        final File old = await write(documents, '${home('s1')}/old.mp3');
        await old.writeAsString('o' * 50);
        await srt('s1');
        await live.runPass();
        await live.requestMeasure();
        Future<int?> bytes() async =>
            (await live.storageView()).entries.single.bytes;
        expect(await bytes(), 50);

        final File fresh = await write(tmp.path, 'src/new.mp3');
        await fresh.writeAsString('n' * 20);
        int? measuredAfterCommit;
        await AudiobookStorage.syncAudioFiles(
          Directory(p.join(documents, home('s1'))),
          <String>[fresh.path],
          contentSink: ManagedLedgerContentSink(db),
          commit: (List<String> landed) async {
            // 写属主行（触发器清字节）；存储页开着时紧接着补量——旧音频还在回收批次里。
            await db.customStatement(
              "UPDATE srt_books SET title = 'swapped' WHERE uid = 's1'",
            );
            await live.requestMeasure();
            measuredAfterCommit = await bytes();
          },
        );
        expect(measuredAfterCommit, 70, reason: '写库之后、删旧音频之前量到的含旧音频');
        expect(old.existsSync(), isFalse);
        expect(await bytes(), isNull, reason: '删完旧音频由同步原语让目录待测，不沿用偏大的字节');
        expect(await live.requestMeasure(), isTrue);
        expect(await bytes(), 20);
      },
    );

    test('回收器删掉持久目录里交回的文件：同一个事务里让罩着它的目录字节失效（BUG-5818 第三轮复审）', () async {
      final ManagedFileKeeper live = ManagedFileKeeper(
        db,
        firstReconcileAfter: const Duration(hours: 1),
      );
      addTearDown(live.stop);
      live.start();
      final File audio = await write(documents, '${home('s2')}/01.mp3');
      final File copy = await write(documents, '${home('s2')}/old.srt');
      await srt('s2');
      await live.runPass();
      await live.requestMeasure();
      Future<int?> bytes() async =>
          (await live.storageView()).entries.single.bytes;
      expect(await bytes(), audio.lengthSync() + copy.lengthSync());

      // 量到一半（已取令牌）时文件被交回、删掉：写回作废，目录待测。
      final ManagedFileLedger ledger = ManagedFileLedger(
        db,
        _areas,
        schemaVersion: kFushiDbSchemaVersion,
      );
      final ManagedMeasureTicket ticket = (await ledger.checkoutForMeasure(
        unmeasuredOnly: false,
      )).single;
      expect(
        await discardIntoManagedReclaim(db, copy.path, isDir: false),
        isTrue,
      );
      await live.runPass();
      expect(copy.existsSync(), isFalse);
      expect(
        await ledger.recordMeasured(ticket, present: true, bytes: 999),
        isFalse,
        reason: '令牌已被回收器清掉：删之前量出的字节写不回去',
      );
      expect(await bytes(), isNull);
      expect(await live.requestMeasure(), isTrue);
      expect(await bytes(), audio.lengthSync());
    });

    test('同名覆盖作废的持久目录：再没人认领时由对账兜底收回', () async {
      final Directory dir = Directory(p.join(documents, home('u2')));
      await write(documents, '${home('u2')}/01.mp3');
      await srt('u2');
      await keeper.runPass();
      await db.customStatement("DELETE FROM srt_books WHERE uid = 'u2'");
      // 释放时刻早于目录最后一次写入：回收器把它当同名覆盖、作废待删、不删。
      clock = DateTime.now().millisecondsSinceEpoch - 60000;
      await db.customStatement(
        'UPDATE managed_files SET state_since = ? WHERE rel_path = ?',
        <Object>[clock, home('u2')],
      );
      await keeper.runPass();
      expect(dir.existsSync(), isTrue);
      expect(await state(home('u2')), isNull, reason: '待删作废，账本不再记它');

      // 过了孤儿最小年龄、仍没人认领：对账收回。
      clock = DateTime.now().millisecondsSinceEpoch + 2 * 3600 * 1000;
      final ManagedReconcileReport report = await keeper.reconcile();
      expect(report.orphans, 1);
      expect(dir.existsSync(), isFalse);
    });
  });

  test('宿主没给区域表时 start 抛（装配错误，不静默）', () async {
    final ManagedFileKeeper bare = ManagedFileKeeper(
      db,
      areas: ManagedAreaTable.none,
    );
    expect(bare.start, throwsStateError);
  });
}
