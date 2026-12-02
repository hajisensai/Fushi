/// 视频来源的成员关系与扫描对账：回收「库里还在、磁盘上已不存在」的视频条目。
///
/// 背景：扫描器只做**单向**导入——把磁盘上有的文件补进库。用户手动删掉视频文件后，
/// `video_books` 行连同挂在它上面的刮削资料（`video_scrape_meta` / `video_metadata_*`）、
/// 规格缓存与封面文件全部残留，客户端照旧列得出来。
///
/// 来源根下「哪个文件属于哪个视频条目」记在来源成员表 `source_entries`（引擎
/// [SourceEntryStore]，v183 E3）：每个成员文件一行 `primary`，多集合集的各集共享同一个
/// `media_uid`（= `book_uid`）。成员关系由库行派生（[videoSourceMembers]），扫描收尾时
/// 整份对齐并按本轮计划标出缺失（[syncVideoSourceMembers]）。缺失策略按宿主取种类登记：
/// app 保留行（BUG-4055 拍板 B，只记 `state = missing`），服务端回收（[pruneMissingVideoRows]，
/// BUG-2809）。
///
/// 回收的边界（有意）：
/// - 只在该来源的成员上动手；上传副本 / 下载产物等不在来源根下的条目没有成员行，不受影响。
/// - 一个条目**全部**成员都缺失、且磁盘上确实不存在才算失效：多集合集少了一集不删整行。
/// - **不删任何用户文件**（`deleteLocalFiles: false`）；**不写跨设备删除墓碑**
///   （`DeleteScope.keepLocalOnly`）——这是「本机文件没了」的本地事实。
/// - 破坏性操作带护栏：库根不存在、空挂载点、失效占比过高都拒绝执行（除非 `force`）；
///   护栏与书 / 漫画根共用（`library_prune_guard.dart`）。
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/library_prune_guard.dart';
import 'package:fushi_engine/media/source_library/source_entry_store.dart';
import 'package:fushi_engine/media/video/external_video.dart'
    show normalizeVideoPath;
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show playlistEntryPaths;
import 'package:fushi_engine/media/video/video_member_file.dart'
    show videoMemberExistsSync;
import 'package:fushi_engine/sync/deletion_propagation.dart';

/// 来源 [sourceId]（扫描根 [rootPath]）的视频成员：rel → 所属视频条目。
///
/// 成员来自 `source_id` = 本来源的行，以及还没有归属（`source_id` 为空，旧版服务端扫进来的）
/// 但文件落在本来源根下的行；每行的主文件与 `playlist_json` 里每集的 `path` 各算一个成员，
/// 不在根下的成员（外部路径、网络清单里的远端地址）不算。没有归属的行按最长根归属：
/// 落在嵌套于本根之下的另一个本地来源根里的成员归那个内层来源（与 v183 E3 回填同口径）。
Future<Map<String, String>> videoSourceMembers(
  FushiDatabase db, {
  required int sourceId,
  required String rootPath,
  required bool isLocal,
}) async {
  final $VideoBooksTable t = db.videoBooks;
  final List<TypedResult> rows =
      await (db.selectOnly(t)
            ..addColumns(<Expression<Object>>[
              t.bookUid,
              t.videoPath,
              t.playlistJson,
              t.sourceId,
            ])
            ..where(t.sourceId.equals(sourceId) | t.sourceId.isNull()))
          .get();
  final List<String> nestedRoots = isLocal
      ? <String>[
          for (final MediaSourceRow s in await db.select(db.mediaSources).get())
            if (s.id != sourceId &&
                s.transport == 'local' &&
                p.isWithin(rootPath, s.rootPath))
              s.rootPath,
        ]
      : const <String>[];
  final Map<String, String> members = <String, String>{};
  for (final TypedResult row in rows) {
    final String uid = row.read(t.bookUid)!;
    final bool unowned = row.read(t.sourceId) == null;
    for (final String path in <String>{
      row.read(t.videoPath) ?? '',
      ...playlistEntryPaths(row.read(t.playlistJson)),
    }) {
      if (path.isEmpty) continue;
      if (unowned &&
          nestedRoots.any((String nested) => p.isWithin(nested, path))) {
        continue;
      }
      final String? rel = sourceEntryRelPath(
        sourceId: sourceId,
        rootPath: rootPath,
        path: path,
        isLocal: isLocal,
      );
      if (rel != null) members.putIfAbsent(rel, () => uid);
    }
  }
  return members;
}

/// 扫描收尾：把来源 [sourceId] 的视频成员整份对齐成库行派生的结果（[videoSourceMembers]）。
///
/// [foundPaths] 非 null 时同时收尾一轮扫描：本轮计划见到的视频文件（[normalizeVideoPath]
/// 归一）与计划里光盘根 [discRoots] 之下的成员（原盘标题是虚拟路径，按盘根认）算见到，
/// 其余成员标成缺失。null = 只对齐成员（扫描后段新建了合集 / 光盘行时补一次），不动状态。
Future<void> syncVideoSourceMembers(
  FushiDatabase db, {
  required int sourceId,
  required String rootPath,
  required bool isLocal,
  Set<String>? foundPaths,
  Iterable<String> discRoots = const <String>[],
  DateTime? now,
}) async {
  final Map<String, String> members = await videoSourceMembers(
    db,
    sourceId: sourceId,
    rootPath: rootPath,
    isLocal: isLocal,
  );
  final p.Context ctx = isLocal ? p.context : p.url;
  Set<String>? seen;
  if (foundPaths != null) {
    final List<String> discs = <String>[
      for (final String d in discRoots) ctx.normalize(d),
    ];
    seen = <String>{
      for (final String rel in members.keys)
        if (_seen(ctx.join(rootPath, rel), ctx, foundPaths, discs)) rel,
    };
  }
  await SourceEntryStore(db).syncMembers(
    sourceId,
    mediaType: SourceLibraryKind.video.dbValue,
    members: <String, SourceMember>{
      for (final MapEntry<String, String> e in members.entries)
        e.key: (uid: e.value, sizeBytes: null, mtimeMs: null),
    },
    seenRels: seen,
    nowMs: (now ?? DateTime.now()).millisecondsSinceEpoch,
  );
}

bool _seen(
  String path,
  p.Context ctx,
  Set<String> foundPaths,
  List<String> discRoots,
) {
  if (foundPaths.contains(normalizeVideoPath(path))) return true;
  final String norm = ctx.normalize(path);
  for (final String disc in discRoots) {
    if (ctx.equals(disc, norm) || ctx.isWithin(disc, norm)) return true;
  }
  return false;
}

/// 对来源 [sourceId]（本地根 [root]）做一次视频对账：成员表里本轮缺失的条目回收。
///
/// 成员表必须已由本轮扫描收尾（[syncVideoSourceMembers] 带 `foundPaths`）；[foundAny] 是
/// 本轮扫描计划见到过任何视频（空挂载点护栏）。[baselineBookUids] 是**本轮扫描导入前**
/// 已是本来源成员的条目：给了就只在这些条目上判失效与算护栏比例——否则「整库改名 /
/// 搬家」时本轮新加的条目会把分母撑大一倍，让本该被拦下的整批删除刚好卡在阈值上放行。
/// [dryRun] 只算不删（返回的 `missing` 即计划删除数，`deleted` 恒 0）。
///
/// 护栏（[force] 全部越过，只留「文件确实不存在」这条判据；给「移除并清理」这类
/// 显式用户意图用）：
/// - 库根不存在 → 拒绝；
/// - 库根在但一个视频文件都枚举不到 → 拒绝（空挂载点）；
/// - 失效成员所在子树疑似脱挂（[isPathInDetachedSubtree]）→ 该条目不判失效；
/// - 失效占比越过 [threshold] → 拒绝。
Future<LibraryPruneReport> pruneMissingVideoRows({
  required FushiDatabase db,
  required VideoBookRepository repository,
  required int sourceId,
  required Directory root,
  required bool foundAny,
  Set<String>? baselineBookUids,
  LibraryPruneThreshold threshold = const LibraryPruneThreshold(),
  bool force = false,
  bool dryRun = false,
  bool Function(String path)? exists,
}) async {
  final bool Function(String path) fileExists = exists ?? videoMemberExistsSync;
  final Map<String, List<SourceEntryRow>> byUid =
      <String, List<SourceEntryRow>>{};
  for (final SourceEntryRow row in await SourceEntryStore(
    db,
  ).entriesOf(sourceId)) {
    final String? uid = row.mediaUid;
    if (uid == null ||
        row.entryRole != SourceEntryRole.primary.dbValue ||
        row.mediaType != SourceLibraryKind.video.dbValue) {
      continue;
    }
    if (baselineBookUids != null && !baselineBookUids.contains(uid)) continue;
    (byUid[uid] ??= <SourceEntryRow>[]).add(row);
  }
  final int considered = byUid.length;
  if (considered == 0) {
    return const LibraryPruneReport(considered: 0, missing: 0, deleted: 0);
  }
  final bool rootExists = await root.exists();
  // 库根不存在 / 空挂载点：绝不 prune。NFS 未挂载 / USB 拔掉会把整库删光，
  // 这是本模块最大的事故面（护栏与书 / 漫画根共用）。
  final String? rootSkip = force
      ? null
      : libraryRootSkipReason(
          rootPath: root.path,
          rootExists: rootExists,
          foundAny: foundAny,
          mediaNoun: 'video files',
        );
  if (rootSkip != null) {
    return LibraryPruneReport(
      considered: considered,
      missing: 0,
      deleted: 0,
      skipped: true,
      skipReason: rootSkip,
    );
  }
  final List<String> stale = <String>[];
  int unreachable = 0;
  byUid.forEach((String uid, List<SourceEntryRow> members) {
    final List<String> paths = <String>[
      for (final SourceEntryRow m in members)
        p.normalize(p.join(root.path, m.relPath)),
    ];
    final bool allGone =
        members.every(
          (SourceEntryRow m) => m.state == SourceEntryState.missing.dbValue,
        ) &&
        !paths.any(fileExists);
    if (!allGone) return;
    if (!force &&
        paths.any((String path) => isPathInDetachedSubtree(path, root.path))) {
      unreachable++;
    } else {
      stale.add(uid);
    }
  });
  if (stale.isEmpty) {
    return LibraryPruneReport(
      considered: considered,
      missing: 0,
      deleted: 0,
      unreachable: unreachable,
    );
  }
  final String? thresholdSkip = force
      ? null
      : threshold.skipReason(stale: stale.length, considered: considered);
  if (thresholdSkip != null) {
    return LibraryPruneReport(
      considered: considered,
      missing: stale.length,
      deleted: 0,
      unreachable: unreachable,
      skipped: true,
      skipReason: thresholdSkip,
    );
  }
  if (dryRun) {
    return LibraryPruneReport(
      considered: considered,
      missing: stale.length,
      deleted: 0,
      unreachable: unreachable,
    );
  }
  // 自己先取刮削租约：拿不到（刮削资料清理在跑）就如实跳过。不靠捕获删除抛出的
  // `StateError` 分辨——那会把数据库自身的 StateError 也当成「租约被占」吞掉。
  // 普通 operation 可以叠加，删除内部再取一次不会自锁。
  final VideoScrapeOperationLease? lease =
      VideoScrapeOperationGate.tryEnterOperation();
  if (lease == null) {
    return LibraryPruneReport(
      considered: considered,
      missing: stale.length,
      deleted: 0,
      unreachable: unreachable,
      skipped: true,
      skipReason: 'video scrape maintenance in progress',
    );
  }
  final List<String> errors = <String>[];
  int deleted = 0;
  try {
    deleted = await repository.deleteVideoBooksAndReclaimAssets(
      stale,
      scope: DeleteScope.keepLocalOnly,
      compactDatabase: false,
      deleteLocalFiles: false,
    );
  } on VideoBooksDeleteException catch (e) {
    // 部分成功：已删的照实计数，失败的行留在库里、下轮再判。
    deleted = e.deletedCount;
    errors.add('$e');
  } on Exception catch (e) {
    errors.add('$e');
  } finally {
    lease.release();
  }
  // 删掉的条目的成员行随之作废（库行没了，成员关系消失）；失败留下的行下轮再判。
  if (deleted > 0) {
    await syncVideoSourceMembers(
      db,
      sourceId: sourceId,
      rootPath: root.path,
      isLocal: true,
    );
  }
  return LibraryPruneReport(
    considered: considered,
    missing: stale.length,
    deleted: deleted,
    unreachable: unreachable,
    errors: errors,
  );
}
