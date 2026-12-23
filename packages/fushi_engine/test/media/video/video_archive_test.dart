// 视频「删除文件，保留记录与封面」（归档，用户 2026-12-17）：`video_archive.dart` 与它在
// 入库 / 对账两端的口径。
//
// 钉子：
// - 归档删本机原件（本体 + sidecar 外挂字幕），行、封面、观看进度、刮削资料、合集成员关系
//   原样留下，标 `archived_at`；挂钩先于删盘拿到候选、删后拿到结果；
// - 原件仍被别的在库条目引用 → 不删、不标，如实报 filesRemain；远端流 / 不在库 → notArchivable；
//   已归档 → alreadyArchived；
// - 重扫对账不回收归档条目（文件不在是用户的本意），同来源真缺失的条目照删；
// - 文件回到盘上、经入库单一入口认回 → 自动取消归档；别的文件入库不碰归档行；
// - 归档时把标记同步出去过的，认回时记一笔「待问要不要取消其他设备上的标记」，不自动取消
//   （拍板台 design-video-archive-reimport，选 a）。
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart'
    show classifyLocalSourceDirectory, scanPlanVideoFoundPaths;
import 'package:fushi_engine/media/source_library/library_prune_guard.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';
import 'package:fushi_engine/media/video/video_archive.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_intake.dart';
import 'package:fushi_engine/media/video/video_library_prune.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show LocalVideoFileDeleteHooks;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

File _touch(String path) {
  final File f = File(path)..createSync(recursive: true);
  f.writeAsBytesSync(List<int>.filled(64, 7));
  return f;
}

LocalVideoFileAdmission _local(String path) => LocalVideoFileAdmission(
  path: path,
  prepare: videoRowDraft(
    VideoRowDraft(title: p.basenameWithoutExtension(path)),
  ),
);

void main() {
  late FushiDatabase db;
  late VideoBookRepository repo;
  late Directory temp;

  setUp(() async {
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(
        setup: (db) => db.execute('PRAGMA foreign_keys = ON'),
      ),
    );
    repo = VideoBookRepository(db);
    temp = await Directory.systemTemp.createTemp('fushi-video-archive-');
    enginePaths = FixedEnginePaths(documents: temp, support: temp, temp: temp);
  });

  tearDown(() async {
    await db.close();
    enginePaths = const UninstalledEnginePaths();
    if (temp.existsSync()) await temp.delete(recursive: true);
  });

  Future<String> admit(String path, {int? sourceId}) async =>
      (await VideoLibraryIntake(db).admitLocalFiles(<LocalVideoFileAdmission>[
        _local(path),
      ], sourceId: sourceId)).single.admittedOrThrow.bookUid;

  Future<VideoBookRow> row(String uid) async => (await repo.getByBookUid(uid))!;

  group('重新导入：其他设备上的归档标记', () {
    Future<String> archivedThenReimported({required bool share}) async {
      final String path = p.join(temp.path, 'lib', 'Movie.mkv');
      _touch(path);
      final String uid = await admit(path);
      await archiveVideoBooks(
        database: db,
        bookUids: <String>[uid],
        shareMark: share,
      );
      expect((await row(uid)).archivedAt, isNotNull);
      expect(await db.videoArchiveRecallPending(), isEmpty, reason: '还没导入');
      _touch(path);
      expect(await admit(path), uid);
      expect((await row(uid)).archivedAt, isNull);
      return uid;
    }

    test('同步过标记：清本机、记待问，同步标记原样不动', () async {
      final String uid = await archivedThenReimported(share: true);
      expect(
        (await db.videoArchiveRecallPending()).map((e) => e.bookUid),
        <String>[uid],
      );
      final VideoArchiveMark mark = (await db.videoArchiveMarks())[uid]!;
      expect(mark.isSharedArchived, isTrue, reason: '不自动取消');
      // 再扫一遍不重复记账，也不丢掉待问。
      await admit(p.join(temp.path, 'lib', 'Movie.mkv'));
      expect(await db.videoArchiveRecallPending(), hasLength(1));
    });

    test('答「一起取消」：同步标记改成取消归档，不再问', () async {
      final String uid = await archivedThenReimported(share: true);
      await db.clearVideoBooksArchived(<String>[uid], share: true);
      expect(await db.videoArchiveRecallPending(), isEmpty);
      final VideoArchiveMark mark = (await db.videoArchiveMarks())[uid]!;
      expect(mark.isShared, isTrue);
      expect(mark.isSharedArchived, isFalse);
    });

    test('答「保留」：同步标记不动，不再问；再次归档并导入才会再问', () async {
      final String uid = await archivedThenReimported(share: true);
      final VideoArchiveMark before = (await db.videoArchiveMarks())[uid]!;
      await db.dismissVideoArchiveRecall(<String>[uid]);
      expect(await db.videoArchiveRecallPending(), isEmpty);
      final VideoArchiveMark after = (await db.videoArchiveMarks())[uid]!;
      expect(after.sharedAt, before.sharedAt);
      expect(after.isSharedArchived, isTrue);
      await archivedThenReimported(share: true);
      expect(await db.videoArchiveRecallPending(), hasLength(1));
    });

    test('只在本机归档过：不问', () async {
      await archivedThenReimported(share: false);
      expect(await db.videoArchiveRecallPending(), isEmpty);
    });

    test('标记是别的设备归档带来的：这台设备导入时不问', () async {
      final String path = p.join(temp.path, 'lib', 'Movie.mkv');
      _touch(path);
      final String uid = await admit(path);
      File(path).deleteSync();
      final int now = DateTime.now().millisecondsSinceEpoch;
      await db.mergeSharedVideoArchiveMarks(
        <String, ({int? archivedAtMs, int stampAt})>{
          uid: (archivedAtMs: now, stampAt: now),
        },
      );
      await db.landVideoBooksArchivedAt(<String, int?>{
        uid: now,
      }, basis: await db.videoArchiveMarks());
      expect((await row(uid)).archivedAt, isNotNull);
      _touch(path);
      await admit(path);
      expect((await row(uid)).archivedAt, isNull);
      expect(await db.videoArchiveRecallPending(), isEmpty);
    });

    test('手动取消归档（用户已答过同步与否）、之后收到别的设备更新的标记：都不问', () async {
      final String uid = await archivedThenReimported(share: true);
      final int later = (await db.videoArchiveMarks())[uid]!.localAt + 1;
      await db.mergeSharedVideoArchiveMarks(
        <String, ({int? archivedAtMs, int stampAt})>{
          uid: (archivedAtMs: later, stampAt: later),
        },
      );
      expect(await db.videoArchiveRecallPending(), isEmpty);
      await db.clearVideoBooksArchived(<String>[uid]);
      expect(await db.videoArchiveRecallPending(), isEmpty);
    });
  });

  test('删原件与 sidecar 字幕；行、封面、进度、刮削资料、合集成员都留下，标已归档', () async {
    final String video = _touch(p.join(temp.path, 'lib', 'Movie.mkv')).path;
    final String sidecar = _touch(
      p.join(temp.path, 'lib', 'Movie.ja.srt'),
    ).path;
    final String cover = _touch(p.join(temp.path, 'covers', 'movie.jpg')).path;
    final String uid = await admit(video);
    await (db.update(db.videoBooks)..where((t) => t.bookUid.equals(uid))).write(
      VideoBooksCompanion(coverPath: Value(rootRegistry.toStored(cover))),
    );
    await VideoProgressStore.of(
      db,
    ).putPosition(VideoProgressKey(uid), positionMs: 4200, at: 1);
    await db.upsertVideoScrapeMeta(
      VideoScrapeMetaCompanion.insert(
        bookUid: uid,
        source: 'tmdb',
        subjectId: '1',
        title: 'Movie',
        scrapedAt: DateTime.now(),
      ),
    );
    await db.customStatement(
      'INSERT INTO media_collections (id, name, collection_type, created_at, '
      "origin) VALUES (7, 'Works', 'playlist', 1, 'user')",
    );
    await db.customStatement(
      'INSERT INTO media_collection_items (collection_id, media_type, '
      "entry_key) VALUES (7, 'video', ?)",
      <Object?>[uid],
    );
    final List<List<String>> before = <List<String>>[];
    final List<LocalFileDeleteReport> after = <LocalFileDeleteReport>[];

    final VideoArchiveResult result = await archiveVideoBooks(
      database: db,
      bookUids: <String>[uid],
      localFileHooks: LocalVideoFileDeleteHooks(
        beforeDelete: (List<String> c) async => before.add(c),
        afterDelete: (LocalFileDeleteReport r) async => after.add(r),
      ),
      now: () => DateTime.fromMillisecondsSinceEpoch(1700000000000),
    );

    expect(result.archived, <String>[uid]);
    expect(result.filesRemain, isEmpty);
    expect(File(video).existsSync(), isFalse);
    expect(File(sidecar).existsSync(), isFalse);
    // 挂钩：删盘前拿到真正要删的候选（本体 + sidecar），删后拿到结果。
    expect(before.single.map(p.normalize).toSet(), <String>{
      p.normalize(video),
      p.normalize(sidecar),
    });
    expect(after.single.removed, hasLength(2));

    final VideoBookRow kept = await row(uid);
    expect(kept.archivedAt, 1700000000000);
    expect(rootRegistry.localPathOrEmpty(kept.coverPath), cover);
    expect(File(cover).existsSync(), isTrue);
    expect(kept.lastPositionMs, 4200);
    expect(await db.getVideoScrapeMeta(uid), isNotNull);
    expect((await db.getCollectionItems(7)).map((m) => m.entryKey), <String>[
      uid,
    ]);
    // 归档后它不再可归档；再归档一次原样不动。
    expect(videoBookArchivable(kept), isFalse);
    final VideoArchiveResult again = await archiveVideoBooks(
      database: db,
      bookUids: <String>[uid],
    );
    expect(again.archived, isEmpty);
    expect(again.alreadyArchived, <String>[uid]);
  });

  test('原件仍被别的在库条目引用：不删、不标，报 filesRemain；远端流 / 不在库不可归档', () async {
    final String shared = _touch(p.join(temp.path, 'lib', 'Shared.mkv')).path;
    final String uid = await admit(shared);
    // 另一条在用的行把同一文件收进了播放列表。
    final String other = await admit(
      _touch(p.join(temp.path, 'lib', 'Other.mkv')).path,
    );
    await (db.update(
      db.videoBooks,
    )..where((t) => t.bookUid.equals(other))).write(
      VideoBooksCompanion(
        playlistJson: Value<List<StoredPlaylistEntry>?>(<StoredPlaylistEntry>[
          StoredPlaylistEntry(title: '1', path: rootRegistry.toStored(shared)),
        ]),
      ),
    );
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value('video/remote'),
        title: const Value('remote'),
        videoPath: Value(StoredPath.external('https://example.com/a.mkv')),
        importedAt: const Value(1),
      ),
    );

    final VideoArchiveResult result = await archiveVideoBooks(
      database: db,
      bookUids: <String>[uid, 'video/remote', 'video/nope'],
    );

    expect(result.archived, isEmpty);
    expect(result.filesRemain, <String>[uid]);
    expect(result.notArchivable, <String>['video/remote', 'video/nope']);
    expect(File(shared).existsSync(), isTrue);
    expect((await row(uid)).archivedAt, isNull);
  });

  test('重扫对账：归档条目不回收，同来源真缺失的条目照删', () async {
    final Directory root = Directory(p.join(temp.path, 'src'))..createSync();
    final int sid = await db.insertMediaSource(
      MediaSourcesCompanion(
        label: const Value('v'),
        mediaKind: const Value('video'),
        rootPath: Value(root.path),
        createdAt: const Value(1),
      ),
    );
    final String keep = _touch(p.join(root.path, 'keep.mkv')).path;
    final String lost = _touch(p.join(root.path, 'lost.mkv')).path;
    final String gone = _touch(p.join(root.path, 'gone.mkv')).path;
    await admit(keep, sourceId: sid);
    final String lostUid = await admit(lost, sourceId: sid);
    final String goneUid = await admit(gone, sourceId: sid);
    expect(
      (await archiveVideoBooks(
        database: db,
        bookUids: <String>[goneUid],
      )).archived,
      <String>[goneUid],
    );
    File(lost).deleteSync(); // 文件意外丢了：这条才是失效条目。

    final Set<String> found = scanPlanVideoFoundPaths(
      (await classifyLocalSourceDirectory(
        root.path,
        kind: SourceLibraryKind.video,
        includePdf: false,
      )).plan,
    );
    await syncVideoSourceMembers(
      db,
      sourceId: sid,
      rootPath: root.path,
      isLocal: true,
      foundPaths: found,
      discRoots: const <String>[],
    );
    final LibraryPruneReport report = await pruneMissingVideoRows(
      db: db,
      repository: repo,
      sourceId: sid,
      root: root,
      foundAny: found.isNotEmpty,
    );

    expect(report.deleted, 1);
    expect(await repo.getByBookUid(lostUid), isNull);
    final VideoBookRow archived = await row(goneUid);
    expect(archived.archivedAt, isNotNull);
  });

  test('文件回到盘上经入库入口认回 → 自动取消归档；别的文件入库不碰归档行', () async {
    final String path = _touch(p.join(temp.path, 'lib', 'Back.mkv')).path;
    final String uid = await admit(path);
    await archiveVideoBooks(database: db, bookUids: <String>[uid]);
    expect((await row(uid)).archivedAt, isNotNull);

    // 别的文件入库：归档行原样。
    await admit(_touch(p.join(temp.path, 'lib', 'Unrelated.mkv')).path);
    expect((await row(uid)).archivedAt, isNotNull);

    // 原件回来（用户拷回 / 重新下载），重扫或重新导入认回同一行。
    _touch(path);
    expect(await admit(path), uid);
    expect((await row(uid)).archivedAt, isNull);
  });

  test('数据库写口：标记只盖未归档的行，清除只清已归档的行', () async {
    final String a = await admit(_touch(p.join(temp.path, 'a.mkv')).path);
    final String b = await admit(_touch(p.join(temp.path, 'b.mkv')).path);
    expect(await db.markVideoBooksArchived(<String>[a], 10), 1);
    expect(await db.markVideoBooksArchived(<String>[a, b], 20), 1);
    expect(await db.videoBooksArchivedAt(<String>[a, b, 'x']), <String, int>{
      a: 10,
      b: 20,
    });
    expect(await db.clearVideoBooksArchived(<String>[a, 'x']), 1);
    expect(await db.clearVideoBooksArchived(<String>[a]), 0);
    expect(await db.videoBooksArchivedAt(<String>[a, b]), <String, int>{b: 20});
  });

  test('BUG-6384：同一普通视频经真实路径与符号链接入库，归档一条不删另一条还在用的文件', () async {
    final String realPath = _touch(p.join(temp.path, 'lib', 'Movie.mkv')).path;
    final String aliasDir = p.join(temp.path, 'alias');
    Directory(aliasDir).createSync(recursive: true);
    final String linkPath = p.join(aliasDir, 'Movie.mkv');
    Link(linkPath).createSync(realPath);

    final String realUid = await admit(realPath);
    final String aliasUid = await admit(linkPath);
    expect(aliasUid, isNot(realUid));

    final VideoArchiveResult result = await archiveVideoBooks(
      database: db,
      bookUids: <String>[realUid],
    );
    expect(result.archived, isEmpty);
    expect(result.filesRemain, <String>[realUid]);
    expect(File(realPath).existsSync(), isTrue);
    expect((await row(realUid)).archivedAt, isNull);
  });

  test('BUG-6384：普通视频断链无法解析真实路径时不删也不标已归档', () async {
    final String brokenPath = p.join(temp.path, 'lib', 'Broken.mkv');
    Directory(p.dirname(brokenPath)).createSync(recursive: true);
    Link(brokenPath).createSync(p.join(temp.path, 'lib', 'NonExistent.mkv'));
    await db.upsertVideoBook(
      VideoBooksCompanion.insert(
        bookUid: 'video/broken-file',
        title: 'Broken',
        videoPath: rootRegistry.toStored(brokenPath),
      ),
    );
    final VideoArchiveResult result = await archiveVideoBooks(
      database: db,
      bookUids: <String>['video/broken-file'],
    );
    expect(result.archived, isEmpty);
    expect(result.filesRemain, <String>['video/broken-file']);
    expect((await row('video/broken-file')).archivedAt, isNull);
  });

  group('在库引用的真实位置解析不了（映射盘断开、网络共享还通）', () {
    /// 一条指着 [path] 的在库条目，[path] 所在的「盘」（目录链接）已经断开。
    Future<String> insertDisconnected(String uid, String fileName) async {
      final String drive = p.join(temp.path, 'drive-target');
      final String mount = p.join(temp.path, 'Z');
      if (!Link(mount).existsSync()) {
        Directory(drive).createSync();
        Link(mount).createSync(drive);
        Directory(drive).deleteSync();
      }
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: uid,
          title: uid,
          videoPath: rootRegistry.toStored(p.join(mount, 'Movies', fileName)),
        ),
      );
      return uid;
    }

    test('末级名相同（不分大小写）：按还在用处理，不删不标', () async {
      final String path = p.join(temp.path, 'share', 'Movie.mkv');
      _touch(path);
      final String uid = await admit(path);
      await insertDisconnected('video/z', 'movie.MKV');
      final VideoArchiveResult result = await archiveVideoBooks(
        database: db,
        bookUids: <String>[uid],
      );
      expect(result.archived, isEmpty);
      expect(result.filesRemain, <String>[uid]);
      expect(File(path).existsSync(), isTrue);
      expect((await row(uid)).archivedAt, isNull);
    });

    test('要删的是链接、真身才与断开的引用同名：同样不删', () async {
      final String real = p.join(temp.path, 'share', 'Movie.mkv');
      _touch(real);
      final String alias = p.join(temp.path, 'lib', 'renamed.mkv');
      Directory(p.dirname(alias)).createSync(recursive: true);
      Link(alias).createSync(real);
      final String uid = await admit(alias);
      await insertDisconnected('video/z', 'Movie.mkv');
      final VideoArchiveResult result = await archiveVideoBooks(
        database: db,
        bookUids: <String>[uid],
      );
      expect(result.archived, isEmpty);
      expect(Link(alias).existsSync(), isTrue);
      expect(File(real).existsSync(), isTrue);
    });

    test('名字对不上的失效引用不挡归档', () async {
      final String path = p.join(temp.path, 'share', 'Movie.mkv');
      _touch(path);
      final String uid = await admit(path);
      await insertDisconnected('video/z1', 'Another.mkv');
      await insertDisconnected('video/z2', 'Third.mkv');
      final VideoArchiveResult result = await archiveVideoBooks(
        database: db,
        bookUids: <String>[uid],
      );
      expect(result.archived, <String>[uid]);
      expect(File(path).existsSync(), isFalse);
    });

    test('确实已被删掉的同名文件（目录还在）不算在用', () async {
      final String path = p.join(temp.path, 'share', 'Movie.mkv');
      _touch(path);
      final String uid = await admit(path);
      final String deleted = p.join(temp.path, 'old', 'Movie.mkv');
      Directory(p.dirname(deleted)).createSync(recursive: true);
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/deleted',
          title: 'deleted',
          videoPath: rootRegistry.toStored(deleted),
        ),
      );
      expect(
        (await archiveVideoBooks(
          database: db,
          bookUids: <String>[uid],
        )).archived,
        <String>[uid],
      );
    });
  });

  test('在库的另一条是改了名的文件链接：名字不同也认得出，不删它指着的文件', () async {
    final String real = p.join(temp.path, 'lib', 'Movie.mkv');
    _touch(real);
    // 同目录还有别的文件，走「按目录成批解析」那条路。
    _touch(p.join(temp.path, 'lib', 'Other.mkv'));
    final String uid = await admit(real);
    await admit(p.join(temp.path, 'lib', 'Other.mkv'));
    final String alias = p.join(temp.path, 'lib', 'totally-different.mkv');
    Link(alias).createSync(real);
    await admit(alias);
    final VideoArchiveResult result = await archiveVideoBooks(
      database: db,
      bookUids: <String>[uid],
    );
    expect(result.archived, isEmpty);
    expect(File(real).existsSync(), isTrue);
  });
}
