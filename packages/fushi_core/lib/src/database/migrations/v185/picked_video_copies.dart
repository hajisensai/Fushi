/// v185 ③：选择器副本全部落到受管区域（拍板台 `design-b3-d3-playlist-ledger`「做」）。
///
/// 修 BUG-2863 之前，选择器交回的**平台临时副本**（iOS import 模式的容器 `tmp/`、安卓
/// provider 解析不出真实路径时的 app cache）原样落库：`video_books.video_path` /
/// `playlist_json` 成员指着一个整根都是缓存的位置（`StorageRootId.wholeRootIsCache`：
/// `temp` / `scratch` / `appCache`）。系统随时清它，清完库里就是坏路径；它也不在受管根上，
/// 受管文件账本登记不到，只能靠删视频时的显式删除路径回收（与账本形成两个删除者）。
///
/// 本步把这些存量副本**挪**进选择器副本区域（[kPickedVideoCopiesArea]，`<support>/imported_videos`），
/// 再按「旧逻辑路径 → 新逻辑路径」整库改写（[rewriteAllStoredPaths]：路径列清单的每一列
/// 与路径类偏好键，`music_video_match_files.path` 这类按视频路径记账的列一并跟上）。
/// 改写发生在 v185 已重建的受管文件触发器之下，新值随写入事务入账本队列；最后按属主
/// 视频行回填一次账本（[ManagedFileLedger.syncOwners]），BUG-2863 之后运行期已收进区域、
/// 但此前没有账本声明的副本也在这一步登记。
///
/// 判「是选择器副本」只看值落在哪个根：视频库里的视频只有选择器副本会落在整根都是缓存的
/// 根里（用户原件、来源里的文件、下载都不在缓存根），不按平台分支。
///
/// 落点：`<区域>/<sanitize(book_uid)>/<fnv1a32(旧逻辑路径)>/<原文件名>`。与运行期
/// `adoptPickedVideoCopy` 同样按书分目录、保留原文件名（标题 / sidecar 派生不变）；多一层
/// 由旧逻辑路径派生的目录，使同一本书里同名的两集（播放列表成员来自不同临时子目录）、
/// 已有的同名副本互不相撞，且落点只由旧值决定、不看盘上现状——中途崩溃重跑时同一个旧值
/// 算出同一个落点。
///
/// 重跑幂等：源还在 → 挪（目标残留先删，半截拷贝不会被当成成品）；源不在、目标在 → 上次
/// 已挪过，只补改写；两者都不在（系统已清掉）→ 原样保留那条坏路径并计数，**不删任何行**。
/// 先挪文件、后改库（改库在一个事务里）：库没改成时旧值仍指着源位置，重跑按上一条补齐。
///
/// 宿主没给出这个区域（备份包内库、内存测试库：根表不带区域表）时整步跳过：包内库的根是
/// 源设备的，不在本机挪文件。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../../../storage/managed_area.dart';
import '../../../storage/storage_root_id.dart';
import '../../../storage/stored_path.dart';
import '../../../storage/stored_path_shape.dart';
import '../../../utils/flush_file.dart';
import '../../../utils/stable_hash.dart';
import '../../../utils/ttu_sanitize.dart';
import '../../database.dart';
import '../../database_host_context.dart';
import '../../managed_file_ledger.dart';
import '../../stored_path_rewrite.dart';
import '../v183/managed_file_triggers.dart';

/// 一次收编的计数。
final class V185PickedCopyReport {
  /// 区域不可用、整步跳过。
  bool skipped = false;

  /// 挪进区域的文件数。
  int moved = 0;

  /// 上次已挪过、这次只补改写的文件数。
  int alreadyMoved = 0;

  /// 源与目标都不在（系统已清掉）、原样保留的旧值个数。
  int missing = 0;

  /// 整库改写掉的不同值个数（含偏好行）。
  int rewritten = 0;
}

/// 收集一个 JSON 路径值里的路径元素，原样返回（只读不改）。
final class _CollectingElements implements PathElementMapper {
  final List<String> values = <String>[];

  @override
  String path(String value) {
    values.add(value);
    return value;
  }

  @override
  String fileUri(String value) {
    values.add(value);
    return value;
  }
}

/// [value] 是整根都是缓存的根里的逻辑路径时返回它。
RootedPath? _cachedRootPath(String value) {
  if (!StoredPath.isFushiForm(value)) return null;
  final StoredPath stored;
  try {
    stored = StoredPath.parse(value);
  } on FormatException {
    return null;
  }
  if (stored is RootedPath && stored.root.wholeRootIsCache) return stored;
  return null;
}

/// 缓存根里的选择器副本在区域里的落点（相对 [area] 所在根，`/` 分隔；见库文档）。
String v185PickedCopyTargetRel(
  ManagedArea area,
  String bookUid,
  RootedPath source,
) {
  final String name = source.rel.split('/').last;
  final String bucket = fnv1a32Hex(utf8.encode(source.encode()));
  return '${area.relativePath}/${sanitizeTtuFilename(bookUid)}/$bucket/$name';
}

/// 跑 v185 ③（见库文档）。
Future<V185PickedCopyReport> adoptCachedPickedVideoCopies(
  FushiDatabase db,
  StorageRootTable roots,
) async {
  final V185PickedCopyReport report = V185PickedCopyReport();
  final ManagedArea? area = roots.managedAreas.byId[kPickedVideoCopiesArea];
  final String? areaRoot = area == null ? null : roots.pathOf(area.root);
  if (area == null || areaRoot == null) {
    report.skipped = true;
    return report;
  }

  final List<String> cachePrefixes = <String>[
    for (final StorageRootId root in StorageRootId.values)
      if (root.wholeRootIsCache) '${StoredPath.rootPrefix}${root.name}/',
  ];
  String mentionsCacheRoot(String column) => <String>[
    for (final String prefix in cachePrefixes) "instr($column, '$prefix') > 0",
  ].join(' OR ');
  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT book_uid, video_path, playlist_json FROM video_books '
        'WHERE ${mentionsCacheRoot('video_path')} '
        'OR ${mentionsCacheRoot('playlist_json')} '
        'ORDER BY book_uid',
      )
      .get();

  // 旧逻辑路径 → 新逻辑路径（同一个旧值被多本书引用时归表序第一本）。
  final Map<String, StoredPath> moves = <String, StoredPath>{};
  for (final QueryRow row in rows) {
    final String bookUid = row.read<String>('book_uid');
    final List<String> values = <String>[row.read<String>('video_path')];
    final String? playlist = row.readNullable<String>('playlist_json');
    if (playlist != null && playlist.isNotEmpty) {
      final _CollectingElements collected = _CollectingElements();
      kPlaylistJsonShape.rewrite(playlist, collected);
      values.addAll(collected.values);
    }
    for (final String value in values) {
      if (moves.containsKey(value)) continue;
      final RootedPath? source = _cachedRootPath(value);
      if (source == null) continue;
      final String targetRel = v185PickedCopyTargetRel(area, bookUid, source);
      final StoredPath target = StoredPath.inRoot(area.root, targetRel);
      final bool landed = await _moveIntoArea(
        source: source,
        sourceRoot: roots.pathOf(source.root),
        target: _absolute(areaRoot, targetRel),
        report: report,
      );
      if (landed) moves[value] = target;
    }
  }

  if (moves.isNotEmpty) {
    report.rewritten = await db.transaction(
      () => rewriteAllStoredPaths(
        db,
        (StoredPath path) => moves[path.encode()] ?? path,
        schemaVersion: 185,
      ),
    );
  }
  await ManagedFileLedger(
    db,
    roots.managedAreas,
    schemaVersion: 185,
  ).syncOwners(ManagedFileOwnerKind.videoBook);
  return report;
}

String _absolute(String root, String rel) =>
    p.joinAll(<String>[root, ...rel.split('/')]);

/// 把 [source] 挪到 [target]；返回目标处此刻是否有这份副本（挪成或上次已挪过）。
Future<bool> _moveIntoArea({
  required RootedPath source,
  required String? sourceRoot,
  required String target,
  required V185PickedCopyReport report,
}) async {
  final File to = File(target);
  final File? from = sourceRoot == null
      ? null
      : File(_absolute(sourceRoot, source.rel));
  if (from == null ||
      FileSystemEntity.typeSync(from.path, followLinks: false) !=
          FileSystemEntityType.file) {
    if (to.existsSync()) {
      report.alreadyMoved++;
      return true;
    }
    report.missing++;
    return false;
  }
  await to.parent.create(recursive: true);
  if (to.existsSync()) await to.delete();
  try {
    await from.rename(to.path);
  } on FileSystemException {
    // 跨卷（EXDEV）rename 失败：拷过去再删源。源删不掉（缓存目录归系统管）不影响结果——
    // 库将指着这份副本，残留的临时文件由系统清。
    await copyFileToDisk(from, to.path);
    try {
      await from.delete();
    } on FileSystemException {
      // 见上。
    }
  }
  report.moved++;
  return true;
}
