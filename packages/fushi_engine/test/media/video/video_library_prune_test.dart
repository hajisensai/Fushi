import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/library_scan/source_library_scanner.dart'
    show
        ScanBlurayDiscItem,
        ScanDvdDiscItem,
        ScanPlan,
        classifyLocalSourceDirectory,
        scanPlanVideoFoundPaths;
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/source_library/library_prune_guard.dart';
import 'package:fushi_engine/media/source_library/source_entry_store.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_library_prune.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 视频来源的成员关系与扫描对账：`video_library_prune.dart`。
///
/// 覆盖三件事，缺一条都会让「删了文件、库里还留着刮削资料」这个现象重新出现：
///   1. 成员只认本来源（或还没归属、文件落在根下）的行，成员表 `source_entries` 由库行派生；
///   2. 失效判据 = 条目的**全部**成员本轮缺失 **且** 文件确实不存在；
///   3. 删除走既有回收路径（行 + 级联的刮削资料），且护栏拦住危险批次。
void main() {
  late FushiDatabase db;
  late VideoBookRepository repo;
  late Directory engineRoot;

  setUp(() {
    // 生产库走 `FushiDatabase._openDb` 的 `applyPragmas`（含 `PRAGMA foreign_keys = ON`），
    // 刮削资料靠 FK 级联清掉；内存测试库要显式打开同一个 pragma，否则测不到真行为。
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(
        setup: (db) => db.execute('PRAGMA foreign_keys = ON'),
      ),
    );
    repo = VideoBookRepository(db);
    // 回收阶段（封面 GC）走 `enginePaths`，宿主进程负责装配；测试里装一份固定根。
    engineRoot = Directory.systemTemp.createTempSync('fushi_prune_engine_');
    enginePaths = FixedEnginePaths(
      documents: engineRoot,
      support: engineRoot,
      temp: engineRoot,
    );
  });

  tearDown(() async {
    await db.close();
    enginePaths = const UninstalledEnginePaths();
    if (engineRoot.existsSync()) engineRoot.deleteSync(recursive: true);
  });

  Future<int> addSource(String rootPath) => db.insertMediaSource(
    MediaSourcesCompanion(
      label: const Value('v'),
      mediaKind: const Value('video'),
      rootPath: Value(rootPath),
      createdAt: Value(DateTime.now().millisecondsSinceEpoch),
    ),
  );

  Future<String> addVideo(String path, {int? sourceId}) async {
    final String uid = 'video/${p.basename(path)}';
    await repo.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value(uid),
        title: Value(p.basenameWithoutExtension(path)),
        videoPath: Value(rootRegistry.toStored(path)),
        importedAt: Value(DateTime.now().millisecondsSinceEpoch),
        sourceId: Value<int?>(sourceId),
      ),
    );
    return uid;
  }

  /// 给 [uid] 登记一份播放列表（各集按写入边界换成库内形态）。
  Future<void> setPlaylist(String uid, List<String> paths) =>
      (db.update(db.videoBooks)..where((t) => t.bookUid.equals(uid))).write(
        VideoBooksCompanion(
          playlistJson: Value<List<StoredPlaylistEntry>?>(<StoredPlaylistEntry>[
            for (int i = 0; i < paths.length; i++)
              StoredPlaylistEntry(
                title: '${i + 1}',
                path: rootRegistry.toStored(paths[i]),
              ),
          ]),
        ),
      );

  /// 与扫描同一条路径：按扫描计划（同一份列目录 + 归类判据，对账自己不列目录，BUG-5658）
  /// 对齐成员并收尾一轮，再对账。
  Future<LibraryPruneReport> prune(
    Directory root,
    int sourceId, {
    Set<String>? baseline,
    bool force = false,
    bool dryRun = false,
    bool Function(String path)? exists,
  }) async {
    final ScanPlan? plan = root.existsSync()
        ? (await classifyLocalSourceDirectory(
            root.path,
            kind: SourceLibraryKind.video,
            includePdf: false,
          )).plan
        : null;
    final Set<String> found = plan == null
        ? <String>{}
        : scanPlanVideoFoundPaths(plan);
    await syncVideoSourceMembers(
      db,
      sourceId: sourceId,
      rootPath: root.path,
      isLocal: true,
      foundPaths: found,
      discRoots: <String>[
        if (plan != null) ...<String>[
          for (final ScanBlurayDiscItem item in plan.blurayDiscs)
            item.discRootPath,
          for (final ScanDvdDiscItem item in plan.dvdDiscs) item.discRootPath,
        ],
      ],
    );
    return pruneMissingVideoRows(
      db: db,
      repository: repo,
      sourceId: sourceId,
      root: root,
      foundAny: found.isNotEmpty,
      baselineBookUids: baseline,
      force: force,
      dryRun: dryRun,
      exists: exists,
    );
  }

  Directory tempRoot() {
    final Directory root = Directory.systemTemp.createTempSync('fushi_prune_');
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
    return root;
  }

  group('videoSourceMembers', () {
    test('本来源的行与没归属、落在根下的行；兄弟目录 / 别的来源 / 网络地址不算', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      final int other = await addSource(p.join(root.parent.path, 'elsewhere'));
      await addVideo(p.join(root.path, 'a.mkv'), sourceId: sid);
      await addVideo(p.join(root.path, 'sub', 'b.mkv'));
      await addVideo(p.join(root.path, 'c.mkv'), sourceId: other);
      await addVideo('${root.path}x${p.separator}d.mkv', sourceId: sid);
      await addVideo('https://example.com/e.mkv', sourceId: sid);
      final String season = await addVideo(
        p.join(root.path, 'S', 'ep1.mkv'),
        sourceId: sid,
      );
      await setPlaylist(season, <String>[
        p.join(root.path, 'S', 'ep1.mkv'),
        p.join(root.path, 'S', 'ep2.mkv'),
      ]);

      final Map<String, String> members = await videoSourceMembers(
        db,
        sourceId: sid,
        rootPath: root.path,
        isLocal: true,
      );

      expect(members, <String, String>{
        'a.mkv': 'video/a.mkv',
        'sub/b.mkv': 'video/b.mkv',
        'S/ep1.mkv': season,
        'S/ep2.mkv': season,
      });
    });

    test('嵌套来源：没有归属的行归内层；本来源的行照认', () async {
      final Directory root = tempRoot();
      final int outer = await addSource(root.path);
      final int inner = await addSource(p.join(root.path, 'Movies'));
      final String orphan = await addVideo(
        p.join(root.path, 'Movies', 'orphan.mkv'),
      );
      final String owned = await addVideo(
        p.join(root.path, 'Movies', 'owned.mkv'),
        sourceId: outer,
      );

      expect(
        await videoSourceMembers(
          db,
          sourceId: outer,
          rootPath: root.path,
          isLocal: true,
        ),
        <String, String>{'Movies/owned.mkv': owned},
      );
      expect(
        await videoSourceMembers(
          db,
          sourceId: inner,
          rootPath: p.join(root.path, 'Movies'),
          isLocal: true,
        ),
        <String, String>{'orphan.mkv': orphan},
      );
    });

    test('收尾一轮：本轮没见到的成员标缺失，库行删掉后成员行随之消失', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      final String here = p.join(root.path, 'here.mkv');
      File(here).writeAsStringSync('x');
      await addVideo(here, sourceId: sid);
      final String goneUid = await addVideo(
        p.join(root.path, 'gone.mkv'),
        sourceId: sid,
      );

      await syncVideoSourceMembers(
        db,
        sourceId: sid,
        rootPath: root.path,
        isLocal: true,
        foundPaths: <String>{p.normalize(here).replaceAll(r'\', '/')},
      );
      expect(
        (await SourceEntryStore(
          db,
        ).missingOf(sid)).map((SourceEntryRow e) => e.relPath),
        <String>['gone.mkv'],
      );

      await db.deleteVideoBook(goneUid);
      await syncVideoSourceMembers(
        db,
        sourceId: sid,
        rootPath: root.path,
        isLocal: true,
      );
      expect(
        (await SourceEntryStore(
          db,
        ).entriesOf(sid)).map((SourceEntryRow e) => e.relPath),
        <String>['here.mkv'],
      );
    });
  });

  group('pruneMissingVideoRows', () {
    test('删掉文件后回收该行与挂在其上的刮削资料', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      final String keepPath = p.join(root.path, 'keep.mkv');
      final String dropPath = p.join(root.path, 'drop.mkv');
      File(keepPath).writeAsStringSync('x');
      File(dropPath).writeAsStringSync('x');
      final String keepUid = await addVideo(keepPath, sourceId: sid);
      final String dropUid = await addVideo(dropPath, sourceId: sid);
      await db.upsertVideoScrapeMeta(
        VideoScrapeMetaCompanion.insert(
          bookUid: dropUid,
          source: 'tmdb',
          subjectId: '1',
          title: 'dropped',
          scrapedAt: DateTime.now(),
        ),
      );
      await db.upsertVideoScrapeMeta(
        VideoScrapeMetaCompanion.insert(
          bookUid: keepUid,
          source: 'tmdb',
          subjectId: '2',
          title: 'kept',
          scrapedAt: DateTime.now(),
        ),
      );

      File(dropPath).deleteSync(); // 用户手动删掉视频文件

      final LibraryPruneReport report = await prune(root, sid);

      expect(report.deleted, 1);
      expect(report.missing, 1);
      expect(await db.getVideoBookByBookUid(dropUid), isNull);
      expect(await db.getVideoBookByBookUid(keepUid), isNotNull);
      // 刮削资料靠 FK 级联清掉——这正是「文件删了资料还在」的那份数据。
      expect(await db.getVideoScrapeMeta(dropUid), isNull);
      expect(await db.getVideoScrapeMeta(keepUid), isNotNull);
      expect(
        (await SourceEntryStore(
          db,
        ).entriesOf(sid)).map((SourceEntryRow e) => e.relPath),
        <String>['keep.mkv'],
        reason: '回收掉的条目的成员行随之删掉',
      );
    });

    test('计划没见到但文件确实还在 → 不判失效（二次确认兜住漏项）', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      final String here = p.join(root.path, 'here.mkv');
      File(here).writeAsStringSync('x');
      await addVideo(here, sourceId: sid);
      await addVideo(p.join(root.path, 'maybe.mkv'), sourceId: sid);

      final LibraryPruneReport report = await prune(
        root,
        sid,
        exists: (String path) => true,
      );

      expect(report.deleted, 0);
      expect(report.missing, 0);
    });

    // BUG-4055：默认存在判据必须是「这一条还在不在」（videoMemberExistsSync）。
    // DVD 标题是虚拟路径，磁盘上没有 TITLE_nn.dvdtitle 这个文件；裸 File.existsSync
    // 会把盘还在的整张 DVD 当成「文件没了」。
    test('DVD 标题按盘上真实文件判：盘在 → 保留，盘没了 → 失效（默认判据）', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      final String here = p.join(root.path, 'here.mkv');
      File(here).writeAsStringSync('x');
      await addVideo(here, sourceId: sid);
      final String liveDisc = p.join(root.path, 'LIVE_DISC');
      Directory(p.join(liveDisc, 'VIDEO_TS')).createSync(recursive: true);
      File(
        p.join(liveDisc, 'VIDEO_TS', 'VIDEO_TS.IFO'),
      ).writeAsStringSync('ifo');
      final String liveUid = await addVideo(
        p.join(liveDisc, 'VIDEO_TS', 'TITLE_01.dvdtitle'),
        sourceId: sid,
      );
      final String goneUid = await addVideo(
        p.join(root.path, 'GONE_DISC', 'VIDEO_TS', 'TITLE_02.dvdtitle'),
        sourceId: sid,
      );

      final LibraryPruneReport report = await prune(root, sid, force: true);

      expect(report.deleted, 1);
      expect(await db.getVideoBookByBookUid(liveUid), isNotNull);
      expect(await db.getVideoBookByBookUid(goneUid), isNull);
    });

    test('库根不存在时拒绝执行（挂载点掉了不能把整库删光）', () async {
      final Directory root = Directory(
        p.join(Directory.systemTemp.path, 'fushi_nfs_missing_${pid}_x'),
      );
      final int sid = await addSource(root.path);
      await addVideo(p.join(root.path, 'a.mkv'), sourceId: sid);
      await addVideo(p.join(root.path, 'b.mkv'), sourceId: sid);

      final LibraryPruneReport report = await prune(root, sid);

      expect(report.skipped, isTrue);
      expect(report.skipReason, contains('library root missing'));
      expect(report.deleted, 0);
      expect(await repo.listAll(), hasLength(2));
    });

    test('失效占比越过护栏 → 不删，给出原因', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      // 25 个条目、20 个缺失：超过 ratio 0.5 且超过 absoluteFloor 10。
      // 留 5 个真文件，免得先被「库根空了」那道护栏拦下。
      for (int i = 0; i < 5; i++) {
        final String path = p.join(root.path, 'here$i.mkv');
        File(path).writeAsStringSync('x');
        await addVideo(path, sourceId: sid);
      }
      for (int i = 0; i < 20; i++) {
        await addVideo(p.join(root.path, 'v$i.mkv'), sourceId: sid);
      }

      final LibraryPruneReport report = await prune(root, sid);

      expect(report.skipped, isTrue);
      expect(report.deleted, 0);
      expect(report.skipReason, contains('exceeds threshold'));
      expect(await repo.listAll(), hasLength(25));
    });

    test('库根在但一个视频都没有（空挂载点）→ 小库也不删', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      // 两条，低于比例护栏的绝对下限——没有这道门就会整库删光。
      await addVideo(p.join(root.path, 'a.mkv'), sourceId: sid);
      await addVideo(p.join(root.path, 'b.mkv'), sourceId: sid);

      final LibraryPruneReport report = await prune(root, sid);

      expect(report.skipped, isTrue);
      expect(report.skipReason, contains('no video files'));
      expect(await repo.listAll(), hasLength(2));
    });

    test('子目录留下空壳（子挂载点掉线）→ 其下条目不判失效；整个目录删掉 → 判失效', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      final String here = p.join(root.path, 'here.mkv');
      File(here).writeAsStringSync('x');
      await addVideo(here, sourceId: sid);
      // disk2 掉线：挂载点目录还在，但是空的。
      final Directory mount = Directory(p.join(root.path, 'disk2'))
        ..createSync();
      final String onMount = await addVideo(
        p.join(mount.path, 'show', 'ep1.mkv'),
        sourceId: sid,
      );
      // 用户把一整季连目录删掉：最近的现存上级是非空的库根。
      final String deletedSeason = await addVideo(
        p.join(root.path, 'season2', 's2e1.mkv'),
        sourceId: sid,
      );

      final LibraryPruneReport report = await prune(root, sid);

      expect(report.unreachable, 1);
      expect(report.deleted, 1);
      expect(await db.getVideoBookByBookUid(onMount), isNotNull);
      expect(await db.getVideoBookByBookUid(deletedSeason), isNull);
    });

    test('给了基线：本轮新入库的条目不进分母（整库改名不能卡着阈值放行）', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      final Set<String> baseline = <String>{};
      // 改名前 20 条，文件已不在旧路径。
      for (int i = 0; i < 20; i++) {
        baseline.add(
          await addVideo(p.join(root.path, 'A', 'old$i.mkv'), sourceId: sid),
        );
      }
      // 本轮扫描在新路径下等量入库。
      for (int i = 0; i < 20; i++) {
        final String path = p.join(root.path, 'B', 'new$i.mkv');
        File(path)
          ..createSync(recursive: true)
          ..writeAsStringSync('x');
        await addVideo(path, sourceId: sid);
      }

      // 不给基线：20/40 = 0.5，恰好不越过阈值，旧行全删——这正是要堵的洞。
      final LibraryPruneReport diluted = await prune(root, sid, dryRun: true);
      expect(diluted.skipped, isFalse);

      final LibraryPruneReport report = await prune(
        root,
        sid,
        baseline: baseline,
      );
      expect(report.considered, 20);
      expect(report.skipped, isTrue);
      expect(report.skipReason, contains('exceeds threshold'));
      expect(await repo.listAll(), hasLength(40));
    });

    test('多集合集：还有一集在就不动；各集全没了才回收整行', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      final String here = p.join(root.path, 'here.mkv');
      File(here).writeAsStringSync('x');
      await addVideo(here, sourceId: sid);
      final String ep1 = p.join(root.path, 'S', 'ep1.mkv');
      final String ep2 = p.join(root.path, 'S', 'ep2.mkv');
      File(ep2)
        ..createSync(recursive: true)
        ..writeAsStringSync('x');
      final String uid = await addVideo(ep1, sourceId: sid);
      await setPlaylist(uid, <String>[ep1, ep2]);

      final LibraryPruneReport partial = await prune(root, sid);
      expect(partial.deleted, 0);
      expect(await db.getVideoBookByBookUid(uid), isNotNull);

      // 整季连目录一起删（只删文件会留下空目录，按「子挂载点掉线」护栏不判失效）。
      Directory(p.dirname(ep2)).deleteSync(recursive: true);
      final LibraryPruneReport all = await prune(root, sid);
      expect(all.deleted, 1);
      expect(await db.getVideoBookByBookUid(uid), isNull);
    });

    test('合集有一集在根外仍在、一集在嵌套来源下：成员表里的集全缺失也不回收整行', () async {
      final Directory root = tempRoot();
      final Directory outside = tempRoot();
      final int sid = await addSource(root.path);
      final int inner = await addSource(p.join(root.path, 'Nested'));
      final String here = p.join(root.path, 'here.mkv');
      File(here).writeAsStringSync('x');
      await addVideo(here, sourceId: sid);
      // 根内那集已删；根外那集（m3u 引用的外部路径）还在；嵌套来源下那集库内按最长根写成
      // 内层来源（`fushi-src://<inner>/…`），这一行归本来源，所以它也是本来源的成员。
      final String ep1 = p.join(root.path, 'S', 'ep1.mkv');
      final String ep2 = p.join(outside.path, 'ep2.mkv');
      File(ep2).writeAsStringSync('x');
      final String ep3 = 'fushi-src://$inner/ep3.mkv';
      final String uid = await addVideo(ep1, sourceId: sid);
      await setPlaylist(uid, <String>[ep1, ep2, ep3]);

      final LibraryPruneReport report = await prune(root, sid, force: true);
      expect(report.deleted, 0);
      expect(await db.getVideoBookByBookUid(uid), isNotNull);
      // 本来源登记的成员确实全缺失（候选成立），挡住回收的是库行上根外的那一集。
      expect(
        <String, String>{
          for (final SourceEntryRow e in await SourceEntryStore(
            db,
          ).entriesOf(sid))
            if (e.mediaUid == uid) e.relPath: e.state,
        },
        <String, String>{
          'S/ep1.mkv': SourceEntryState.missing.dbValue,
          'Nested/ep3.mkv': SourceEntryState.missing.dbValue,
        },
      );

      // 根外那集也删了：它在不在不归本来源判，整行仍保留。
      File(ep2).deleteSync();
      expect((await prune(root, sid, force: true)).deleted, 0);
      expect(await db.getVideoBookByBookUid(uid), isNotNull);
    });

    test('videoRowGoneUnderRoot：全部成员在根下且都不在才算失效', () {
      final String root = p.join(Directory.systemTemp.path, 'lib');
      final String a = p.join(root, 'a.mkv');
      final String b = p.join(root, 'N', 'b.mkv');
      bool none(String _) => false;
      expect(
        videoRowGoneUnderRoot(
          paths: <String>[a, b],
          sourceId: 1,
          rootPath: root,
          exists: none,
        ),
        isTrue,
      );
      expect(
        videoRowGoneUnderRoot(
          paths: <String>[a, b],
          sourceId: 1,
          rootPath: root,
          exists: (String path) => path == b,
        ),
        isFalse,
      );
      expect(
        videoRowGoneUnderRoot(
          paths: <String>[a, 'https://h/b.mkv'],
          sourceId: 1,
          rootPath: root,
          exists: none,
        ),
        isFalse,
      );
      expect(
        videoRowGoneUnderRoot(
          paths: <String>[a, p.join(Directory.systemTemp.path, 'x.mkv')],
          sourceId: 1,
          rootPath: root,
          exists: none,
        ),
        isFalse,
      );
      expect(
        videoRowGoneUnderRoot(
          paths: const <String>[],
          sourceId: 1,
          rootPath: root,
          exists: none,
        ),
        isFalse,
      );
    });

    test('刮削资料清理在跑（拿不到租约）→ 跳过并如实报告', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      final String here = p.join(root.path, 'here.mkv');
      File(here).writeAsStringSync('x');
      await addVideo(here, sourceId: sid);
      await addVideo(p.join(root.path, 'gone.mkv'), sourceId: sid);
      final VideoScrapeOperationLease maintenance =
          VideoScrapeOperationGate.tryEnterMaintenance()!;
      addTearDown(maintenance.release);

      final LibraryPruneReport report = await prune(root, sid);

      expect(report.skipped, isTrue);
      expect(report.skipReason, contains('maintenance'));
      expect(report.missing, 1);
      expect(await repo.listAll(), hasLength(2));
    });

    test('force（显式「移除并清理」）：库根整个删掉了也照清', () async {
      final Directory root = Directory.systemTemp.createTempSync(
        'fushi_prune_',
      );
      final int sid = await addSource(root.path);
      await addVideo(p.join(root.path, 'a.mkv'), sourceId: sid);
      await addVideo(p.join(root.path, 'b.mkv'), sourceId: sid);
      root.deleteSync(recursive: true);

      final LibraryPruneReport report = await prune(root, sid, force: true);

      expect(report.deleted, 2);
      expect(await repo.listAll(), isEmpty);
    });

    test('force 越过护栏后照删；dryRun 只算不删', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      for (int i = 0; i < 20; i++) {
        await addVideo(p.join(root.path, 'v$i.mkv'), sourceId: sid);
      }

      final LibraryPruneReport dry = await prune(
        root,
        sid,
        force: true,
        dryRun: true,
      );
      expect(dry.missing, 20);
      expect(dry.deleted, 0);
      expect(await repo.listAll(), hasLength(20));

      final LibraryPruneReport forced = await prune(root, sid, force: true);
      expect(forced.deleted, 20);
      expect(await repo.listAll(), isEmpty);
    });

    test('幂等：再跑一次没有可删的', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      final String keep = p.join(root.path, 'keep.mkv');
      File(keep).writeAsStringSync('x');
      await addVideo(keep, sourceId: sid);
      final String path = p.join(root.path, 'a.mkv');
      File(path).writeAsStringSync('x');
      await addVideo(path, sourceId: sid);
      File(path).deleteSync();

      final LibraryPruneReport first = await prune(root, sid);
      final LibraryPruneReport second = await prune(root, sid);

      expect(first.deleted, 1);
      expect(second.deleted, 0);
      expect(second.missing, 0);
    });

    test('库根之外的行（下载产物 / 上传副本）不受影响', () async {
      final Directory root = tempRoot();
      final int sid = await addSource(root.path);
      final String outside = p.join(
        root.parent.path,
        'downloads',
        'elsewhere.mkv',
      );
      await addVideo(outside);
      await addVideo('https://example.com/a.mkv', sourceId: sid);

      final LibraryPruneReport report = await prune(root, sid, force: true);

      expect(report.considered, 0);
      expect(report.deleted, 0);
      expect(await repo.listAll(), hasLength(2));
    });
  });
}

/// JSON 字符串字面量（路径里的反斜杠转义）。
