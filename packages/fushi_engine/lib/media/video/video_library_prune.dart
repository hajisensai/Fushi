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
/// - 成员表只用来**挑候选**（本来源登记的成员全部缺失的条目），不当条目的成员全集：
///   判失效按库行——这一行的**全部**成员路径（`video_path` 加 `playlist_json` 每集）都落在
///   本来源根下、且磁盘上确实都不存在才算失效（[videoRowGoneUnderRoot]）。多集合集少了一集
///   不删整行；有一集在根外（m3u 引用的外部路径、网络地址）就不归本来源判，整行保留——根外
///   那块盘在不在不受本来源的护栏约束；落在嵌套来源下的那集照样按文件判（它也在本根下）。
/// - 已归档的条目（`video_books.archived_at`：用户删了原件、留了记录）不是失效条目，
///   一律不回收（用户 2026-12-17）。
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
/// 落在嵌套于本根之下的另一个本地来源根里的成员归那个内层来源（与 v183 E3 回填同口径）；
/// 本来源的行照认嵌套来源下的成员（库内按最长根写成内层来源的 `fushi-src://`，见 [_memberRel]）。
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
  // 嵌套在本根下的其他本地来源：id → 它的根在本根下的 rel 前缀（`/` 分隔）。
  final Map<int, String> nested = isLocal
      ? <int, String>{
          for (final MediaSourceRow s in await db.select(db.mediaSources).get())
            if (s.id != sourceId &&
                s.transport == 'local' &&
                p.isWithin(rootPath, s.rootPath))
              s.id: p
                  .relative(s.rootPath, from: rootPath)
                  .replaceAll(r'\', '/'),
        }
      : const <int, String>{};
  final List<String> nestedRoots = <String>[
    for (final String rel in nested.values) p.join(rootPath, rel),
  ];
  final Map<String, String> members = <String, String>{};
  for (final TypedResult row in rows) {
    final String uid = row.read(t.bookUid)!;
    final bool unowned = row.read(t.sourceId) == null;
    for (final StoredPath stored in <StoredPath>{
      ?row.readWithConverter<StoredPath?, String>(t.videoPath),
      for (final StoredPlaylistEntry entry
          in row.readWithConverter<List<StoredPlaylistEntry>?, String>(
                t.playlistJson,
              ) ??
              const <StoredPlaylistEntry>[])
        ?entry.path.readable,
    }) {
      final String? rel = _memberRel(
        stored,
        sourceId: sourceId,
        rootPath: rootPath,
        isLocal: isLocal,
        unowned: unowned,
        nested: nested,
        nestedRoots: nestedRoots,
      );
      if (rel != null) members.putIfAbsent(rel, () => uid);
    }
  }
  return members;
}

/// 一个成员路径 [stored] 在来源 [sourceId]（根 [rootPath]）里的 rel；不归本来源时 null。
///
/// 来源路径（`fushi-src://`）按库内形态直接换算，不先解析成本机路径再比前缀（解析结果的
/// 写法随机器而变：盘符大小写、`/private/var` 链接）：本来源的取它的 rel；嵌套在本根下的
/// 内层来源（[nested]）的，[unowned] 行按最长根归内层（null），本来源的行接上内层根的前缀
/// 照认；别的来源一律不算。其余形态解析成本机路径按根判，[unowned] 行落在 [nestedRoots]
/// 下的归内层来源。
String? _memberRel(
  StoredPath stored, {
  required int sourceId,
  required String rootPath,
  required bool isLocal,
  required bool unowned,
  required Map<int, String> nested,
  required List<String> nestedRoots,
}) {
  if (stored is SourcePath) {
    if (stored.sourceId == sourceId) {
      return sourceEntryRelOfSourceUri(stored.encode(), sourceId);
    }
    final String? prefix = nested[stored.sourceId];
    if (unowned || prefix == null) return null;
    return stored.rel.isEmpty ? prefix : '$prefix/${stored.rel}';
  }
  final String path = rootRegistry.localPathOrEmpty(stored);
  if (path.isEmpty) return null;
  if (unowned && nestedRoots.any((String root) => p.isWithin(root, path))) {
    return null;
  }
  return sourceEntryRelPath(
    sourceId: sourceId,
    rootPath: rootPath,
    path: path,
    isLocal: isLocal,
  );
}

/// 扫描收尾：把来源 [sourceId] 的视频成员整份对齐成库行派生的结果（[videoSourceMembers]）。
///
/// [foundPaths] 非 null 时同时收尾一轮扫描：本轮计划见到的视频文件（[normalizeVideoPath]
/// 归一）与计划里光盘根 [discRoots] 之下的成员（原盘标题是虚拟路径，按盘根认）算见到，
/// 其余成员标成缺失。null = 只对齐成员（扫描后段新建了合集 / 光盘行时补一次），不动状态。
/// [fingerprintOf] 给远端成员的内容指纹（列目录顺带给出，本地来源不给）。
///
/// 读库行与写成员表在同一个事务里：中间被用户删掉的条目不会又被写成认领。
Future<void> syncVideoSourceMembers(
  FushiDatabase db, {
  required int sourceId,
  required String rootPath,
  required bool isLocal,
  Set<String>? foundPaths,
  Iterable<String> discRoots = const <String>[],
  String? Function(String path)? fingerprintOf,
  DateTime? now,
}) => db.transaction(() async {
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
        e.key: (
          uid: e.value,
          sizeBytes: null,
          mtimeMs: null,
          signature: fingerprintOf?.call(ctx.join(rootPath, e.key)),
        ),
    },
    seenRels: seen,
    nowMs: (now ?? DateTime.now()).millisecondsSinceEpoch,
  );
});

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

/// 纯函数：一个视频库行（全部成员路径 [paths]：`video_path` 加 `playlist_json` 每集）在本地
/// 来源 [sourceId]（根 [rootPath]）的对账里算不算失效：每个成员都落在根下（含嵌套在本根下
/// 的其他来源根）且 [exists] 判不存在才算。有成员在根外（外部路径、网络地址）或成员为空的
/// 行一律不算——那些成员在不在不归本来源判。
bool videoRowGoneUnderRoot({
  required List<String> paths,
  required int sourceId,
  required String rootPath,
  required bool Function(String path) exists,
}) {
  if (paths.isEmpty) return false;
  for (final String path in paths) {
    if (sourceEntryRelPath(
          sourceId: sourceId,
          rootPath: rootPath,
          path: path,
          isLocal: true,
        ) ==
        null) {
      return false;
    }
    if (exists(path)) return false;
  }
  return true;
}

/// [uids] 各自库行的全部成员路径（`video_path` 加 `playlist_json` 每集，去空去重）；行不在
/// 的 uid 不出现在结果里。
Future<Map<String, List<String>>> _videoRowMemberPaths(
  FushiDatabase db,
  List<String> uids,
) async {
  final $VideoBooksTable t = db.videoBooks;
  final Map<String, List<String>> out = <String, List<String>>{};
  const int chunk = 500;
  for (int i = 0; i < uids.length; i += chunk) {
    final List<String> part = uids.sublist(
      i,
      i + chunk > uids.length ? uids.length : i + chunk,
    );
    final List<TypedResult> rows =
        await (db.selectOnly(t)
              ..addColumns(<Expression<Object>>[
                t.bookUid,
                t.videoPath,
                t.playlistJson,
              ])
              ..where(t.bookUid.isIn(part)))
            .get();
    for (final TypedResult row in rows) {
      out[row.read(t.bookUid)!] = <String>[
        ...<String>{
          rootRegistry.localPathOrEmpty(
            row.readWithConverter<StoredPath?, String>(t.videoPath),
          ),
          ...playlistEntryPaths(
            row.readWithConverter<List<StoredPlaylistEntry>?, String>(
              t.playlistJson,
            ),
          ),
        }.where((String path) => path.isNotEmpty),
      ];
    }
  }
  return out;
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
  // 候选：本来源登记的成员全部缺失的条目。成员表不是条目的成员全集（根外的集不登记、
  // 嵌套来源下的集登记在内层来源上），失效与否回到库行上判。
  final List<String> missingAll = <String>[
    for (final MapEntry<String, List<SourceEntryRow>> e in byUid.entries)
      if (e.value.every(
        (SourceEntryRow m) => m.state == SourceEntryState.missing.dbValue,
      ))
        e.key,
  ];
  // 已归档的条目（用户删了原件、留了记录，`video_books.archived_at`）文件不在是用户的
  // 本意，不是「失效」：不回收、不计入失效占比护栏。
  final Set<String> archived = (await db.videoBooksArchivedAt(
    missingAll,
  )).keys.toSet();
  final List<String> candidates = <String>[
    for (final String uid in missingAll)
      if (!archived.contains(uid)) uid,
  ];
  final Map<String, List<String>> rowPaths = await _videoRowMemberPaths(
    db,
    candidates,
  );
  final List<String> stale = <String>[];
  int unreachable = 0;
  for (final String uid in candidates) {
    final List<String>? paths = rowPaths[uid];
    if (paths == null) continue; // 行已不在（别处删了），成员行由下轮同步收掉。
    if (!videoRowGoneUnderRoot(
      paths: paths,
      sourceId: sourceId,
      rootPath: root.path,
      exists: fileExists,
    )) {
      continue;
    }
    if (!force &&
        paths.any((String path) => isPathInDetachedSubtree(path, root.path))) {
      unreachable++;
    } else {
      stale.add(uid);
    }
  }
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
