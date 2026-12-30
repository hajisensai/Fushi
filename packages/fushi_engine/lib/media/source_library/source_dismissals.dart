/// 来源扫描跳过「用户从库里移除了」的文件（反馈 XuYRmdvJOi）：所有扫描器的唯一入口。
///
/// 标记由删除事务写（core `database_source_dismissals.part.dart`）。每个扫描器在划出本轮的
/// 归组单元（一本书、一卷漫画、一个游戏目录、一个视频文件）之后、导入之前调一次
/// [settleSourceDismissals]，把返回的那些从计划里去掉；不各自判断。
library;

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/source_entry_store.dart';
import 'package:fushi_engine/storage/path_containment.dart' show slashPathUnder;

/// 索引键 [member] 是单元 [container] 自己或它里面的（都是来源根下的正斜杠相对路径）；
/// 来源根本身就是那个单元时 [container] 是 `.`。
bool sourceUnitContains(String container, String member) =>
    container == '.' ||
    member == container ||
    slashPathUnder(container, member) != null;

/// 来源 [sourceId] 本轮扫描开始时结算「已移除」标记，返回本轮要跳过的 rel。
///
/// [units] 是本轮划出的归组单元：rel → 绝对路径（远端为远端路径）。对每条标记：
/// - 单元还在原处：跳过。但它以前某一轮已经不在过、现在又出现、而且内容指纹对不上——那是
///   用户后来放进来的另一个文件，撤掉标记照常导入（移除时没取到指纹的没法比，照旧跳过）；
/// - 单元不在原处：在本轮还没有认领、也没有标记的单元里找内容指纹相同的，找到就是挪了位置
///   或改了名的同一个，标记跟过去、照样跳过；找不到就记成「这一轮没见到」，标记留着
///   （盘可能只是没挂上）。
///
/// [containers] 是内部成员不逐个列出的单元（原盘：标题是盘内的虚拟路径）的 rel：落在它们之下
/// 的标记按「还在原处」算。[fingerprintOf] 给远端单元的指纹（列目录顺带的元数据）；本地单元现场 stat。
/// 没有任何标记的来源（绝大多数）只查一次表。
Future<Set<String>> settleSourceDismissals(
  FushiDatabase db, {
  required int sourceId,
  required Map<String, String> units,
  required bool isLocal,
  Iterable<String> containers = const <String>[],
  String? Function(String path)? fingerprintOf,
}) async {
  final List<SourceEntryRow> marks = await db.dismissedSourceEntries(sourceId);
  if (marks.isEmpty) return const <String>{};
  String? fingerprint(String path) =>
      isLocal ? localSourceUnitFingerprint(path) : fingerprintOf?.call(path);

  final Set<String> skip = <String>{};
  final List<String> released = <String>[];
  final List<SourceEntriesCompanion> updates = <SourceEntriesCompanion>[];
  final List<SourceEntryRow> moved = <SourceEntryRow>[];
  for (final SourceEntryRow mark in marks) {
    final String? path = units[mark.relPath];
    if (path == null &&
        containers.any((String c) => sourceUnitContains(c, mark.relPath))) {
      skip.add(mark.relPath);
      if (mark.state == SourceEntryState.missing.dbValue) {
        updates.add(
          mark
              .toCompanion(false)
              .copyWith(state: Value<String>(SourceEntryState.present.dbValue)),
        );
      }
      continue;
    }
    if (path == null) {
      moved.add(mark);
      continue;
    }
    if (mark.state == SourceEntryState.missing.dbValue) {
      final String? now = fingerprint(path);
      if (now != null && mark.contentFp != null && now != mark.contentFp) {
        released.add(mark.relPath);
        continue;
      }
      updates.add(
        mark
            .toCompanion(false)
            .copyWith(state: Value<String>(SourceEntryState.present.dbValue)),
      );
    }
    skip.add(mark.relPath);
  }

  if (moved.isNotEmpty) {
    final Map<String, List<SourceEntryRow>> byFingerprint =
        <String, List<SourceEntryRow>>{};
    for (final SourceEntryRow mark in moved) {
      if (mark.contentFp case final String fp) {
        (byFingerprint[fp] ??= <SourceEntryRow>[]).add(mark);
      }
    }
    final Set<String> relocated = <String>{};
    if (byFingerprint.isNotEmpty) {
      final Set<String> settled = <String>{
        for (final SourceEntryRow row in await SourceEntryStore(
          db,
        ).entriesOf(sourceId))
          row.relPath,
      };
      for (final MapEntry<String, String> unit in units.entries) {
        if (byFingerprint.isEmpty) break;
        if (settled.contains(unit.key)) continue;
        final String? fp = fingerprint(unit.value);
        final List<SourceEntryRow>? from = byFingerprint[fp];
        if (fp == null || from == null) continue;
        final SourceEntryRow mark = from.removeLast();
        if (from.isEmpty) byFingerprint.remove(fp);
        relocated.add(mark.relPath);
        released.add(mark.relPath);
        updates.add(
          mark
              .toCompanion(false)
              .copyWith(
                relPath: Value<String>(unit.key),
                state: Value<String>(SourceEntryState.present.dbValue),
              ),
        );
        skip.add(unit.key);
      }
    }
    for (final SourceEntryRow mark in moved) {
      if (relocated.contains(mark.relPath) ||
          mark.state == SourceEntryState.missing.dbValue) {
        continue;
      }
      updates.add(
        mark
            .toCompanion(false)
            .copyWith(state: Value<String>(SourceEntryState.missing.dbValue)),
      );
    }
  }
  await SourceEntryStore(
    db,
  ).write(sourceId, upserts: updates, deletes: released);
  return skip;
}

/// 来源页「已移除的」里的一条：一个被移除的库条目（多集视频的各集并成一条）。
class RemovedSourceItem {
  /// 见类文档。
  const RemovedSourceItem({
    required this.uid,
    required this.relPaths,
    required this.removedAt,
  });

  /// 被移除条目原来的库身份。
  final String uid;

  /// 它在来源根下的全部文件（相对路径，已排序）。
  final List<String> relPaths;

  /// 用户移除它的时刻（毫秒）。
  final int removedAt;

  /// 显示名：单个文件 / 目录取自己的名字（去媒体扩展名）；多个文件取它们共同所在的目录。
  String get title {
    if (relPaths.length == 1) return _nameOf(relPaths.single);
    final List<String> dirs = <String>[
      for (final String rel in relPaths) p.url.dirname(rel),
    ];
    final String first = dirs.first;
    return first != kSourceEntryRootRel &&
            dirs.every((String dir) => dir == first)
        ? _decoded(p.url.basename(first))
        : _nameOf(relPaths.first);
  }

  static String _nameOf(String rel) {
    final String base = _decoded(p.url.basename(rel));
    final String extension = p.url.extension(base);
    // 目录名里的点（`Vol.1`、`v1.02`）不是扩展名：只去掉像扩展名的那种尾巴。
    return RegExp(r'^\.[A-Za-z][A-Za-z0-9]{1,5}$').hasMatch(extension) &&
            base.length > extension.length
        ? base.substring(0, base.length - extension.length)
        : base;
  }

  static String _decoded(String name) {
    try {
      return Uri.decodeComponent(name);
    } on ArgumentError {
      return name;
    }
  }
}

/// 来源 [sourceId] 里用户移除过、文件还在来源里的条目（最近移除的在前）。
///
/// 最近一轮扫描没见到的不列（没有东西可恢复）；视频文件用户后来又自己加回库里、还没重扫的
/// 也不列（成员表在下次扫描时才把它改回认领）。
Future<List<RemovedSourceItem>> removedSourceItems(
  FushiDatabase db,
  int sourceId,
) async {
  final List<SourceEntryRow> marks = <SourceEntryRow>[
    for (final SourceEntryRow row in await db.dismissedSourceEntries(sourceId))
      if (row.state != SourceEntryState.missing.dbValue) row,
  ];
  if (marks.isEmpty) return const <RemovedSourceItem>[];
  final Set<String> back = <String>{};
  if (marks.first.mediaType == SourceLibraryKind.video.dbValue) {
    final Map<StoredPath, String> relByStored = <StoredPath, String>{
      for (final SourceEntryRow row in marks)
        StoredPath.inSource(
          sourceId,
          row.relPath == kSourceEntryRootRel ? '' : row.relPath,
        ): row.relPath,
    };
    for (final VideoBookRow row in await db.videoBooksAtStoredPaths(
      relByStored.keys.toSet(),
    )) {
      if (relByStored[row.videoPath] case final String rel) back.add(rel);
    }
  }
  final Map<String, List<SourceEntryRow>> byUid =
      <String, List<SourceEntryRow>>{};
  for (final SourceEntryRow row in marks) {
    if (back.contains(row.relPath)) continue;
    (byUid[row.mediaUid ?? row.relPath] ??= <SourceEntryRow>[]).add(row);
  }
  return <RemovedSourceItem>[
    for (final MapEntry<String, List<SourceEntryRow>> e in byUid.entries)
      RemovedSourceItem(
        uid: e.key,
        relPaths: <String>[
          for (final SourceEntryRow row in e.value) row.relPath,
        ]..sort(),
        removedAt: e.value.first.firstMissingAt ?? 0,
      ),
  ];
}

/// 书 / 漫画刚从 [path] 导入成 [bookKey]：来源里这个文件若带着「已移除」标记，改回认领
/// （用户自己又把它加回来了）。原样返回 [bookKey]，导入器在收尾处套一层即可。
Future<String> reclaimDismissedBookSource(
  FushiDatabase db, {
  required String path,
  required String bookKey,
}) async {
  final EpubBookRow? row = await db.getEpubBook(bookKey);
  if (row != null) {
    await db.reclaimDismissedSourceEntries(
      mediaTypes: kBookRowSourceMediaTypes,
      path: path,
      uid: row.uid,
    );
  }
  return bookKey;
}
