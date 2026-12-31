/// library 域：视频「删除文件，保留记录与封面」（归档）与取消归档（用户 2026-12-17）。
///
/// 声明在 `packages/fushi_cli/lib/src/ops/specs/library_archive_ops.dart`（CLI
/// `fushi_cli library archive` / `unarchive` 引用同一对象）；实现落到视频页按钮背后的同一组
/// 方法：[archiveVideoBooksKeepingRecord]（删除确认框「只删文件」、合集菜单「删除文件，保留
/// 记录」）与 [unarchiveVideoBooks]（卡片 / 详情页「取消归档」）。
///
/// 取消归档可撤销：执行前记下各条的归档时刻，撤销时按原时刻放回——只放回此刻仍未归档、
/// 本机原件仍不在盘上的条目（期间文件回来了、被重新导入的，标记不该再盖回去）。
library;

import 'package:fushi_engine/media/video/library/video_download_job_records.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_archive.dart'
    show VideoArchiveResult, VideoArchiveUse;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_originals.dart'
    show videoBookFilesOnDisk;

import 'package:fushi/src/media/video/video_library_delete.dart';
import 'package:fushi/src/models/app_model.dart' show downloadCenterProvider;
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/ops/ctl_library_lookup.dart';
import 'package:fushi/src/ops/ctl_library_entries.dart';
import 'package:fushi/src/ops/op_context.dart';

/// 归档 / 取消归档两条操作（路由由 [FushiOp.route] 派生，挂在 `buildDomainOpRoutes` 下）。
List<FushiOp> buildLibraryArchiveOps(OpContext context) =>
    buildLibraryArchiveOpsFor(
      database: () => context.appModel.database,
      pipeline: () =>
          context.ref.read(downloadCenterProvider).videoDownloadPipelineService,
      gates: context.gates,
    );

/// 操作本体：依赖按回调注入（测试给真库、不起 app）。
List<FushiOp> buildLibraryArchiveOpsFor({
  required FushiDatabase Function() database,
  required VideoDownloadJobController? Function() pipeline,
  required OpGates gates,
}) => <FushiOp>[
  LibraryArchiveOps.archive.bind(
    handler: (OpArgs args) async {
      final FushiDatabase db = database();
      final VideoArchiveResult result = await archiveVideoBooksKeepingRecord(
        database: db,
        pipeline: pipeline(),
        bookUids: await _targetUids(db, args),
        syncMark: args.boolean(LibraryArchiveOps.syncArchive) ?? false,
      );
      return _archiveJson(result);
    },
    availability: gates.video,
    availabilityFor: gates.writes,
  ),
  LibraryArchiveOps.unarchive.bind(
    handler: (OpArgs args) async {
      final FushiDatabase db = database();
      final List<String> uids = await _targetUids(db, args);
      final Set<String> archived = (await db.videoBooksArchivedAt(
        uids,
      )).keys.toSet();
      // 选了同步时把请求里的全部条目交下去：本机没归档、但其他设备上标着「已归档」的
      // （本机还有原件）也要能一起取消。
      final bool sync = args.boolean(LibraryArchiveOps.syncUnarchive) ?? false;
      await unarchiveVideoBooks(
        database: db,
        bookUids: sync ? uids : archived,
        syncMark: sync,
      );
      return <String, Object?>{
        'unarchived': <String>[
          for (final String uid in uids)
            if (archived.contains(uid)) _wire(uid),
        ],
      };
    },
    availability: gates.video,
    availabilityFor: gates.writes,
    undo: OpUndo(
      capture: (OpArgs args) async {
        final FushiDatabase db = database();
        final List<String> uids = await _targetUids(db, args);
        final Map<String, VideoArchiveMark> marks = await db
            .videoArchiveMarks();
        return <String, Object?>{
          'archivedAt': await db.videoBooksArchivedAt(uids),
          // 这次连同步标记一起取消的：撤销时把「已归档」重新同步出去。
          if (args.boolean(LibraryArchiveOps.syncUnarchive) ?? false)
            'sharedArchivedAt': <String, int>{
              for (final String uid in uids)
                if (marks[uid]?.sharedArchivedAt case final int at) uid: at,
            },
        };
      },
      aroundRun: (Future<Object?> Function() run, Map<String, Object?> _) =>
          database().writeLockedTransaction(run),
      record: (OpArgs args, Map<String, Object?> before, Object? result) =>
          OpUndoRecord(
            payload: before,
            before: '${(before['archivedAt'] as Map?)?.length ?? 0} 条已归档',
            after: '取消归档',
          ),
      ownedFields: const <String>{'archivedAt', 'sharedArchivedAt'},
      // 只有选了同步的那次才动过同步标记；没选的（和没有这个参数时的旧记录）只还原本机标记。
      affectedFields: (Map<String, Object?> payload) => <String>{
        'archivedAt',
        if (payload.containsKey('sharedArchivedAt')) 'sharedArchivedAt',
      },
      restore: ConditionalRestore(
        (Map<String, Object?> payload, Set<String> ownedFields) =>
            _revertUnarchive(database(), payload, ownedFields: ownedFields),
      ),
    ),
  ),
];

/// 参数里的条目键与合集 → 视频 uid（去重、保序）。键只收 `video:<id>`；合集展开成它的
/// 视频成员。一个都没给 / 键不对 / 合集不存在都在动手之前拒绝。
Future<List<String>> _targetUids(FushiDatabase db, OpArgs args) async {
  final List<String> keys = args.strings(LibraryArchiveOps.keys);
  final List<String> collections = args.strings(LibraryArchiveOps.collections);
  if (keys.isEmpty && collections.isEmpty) {
    throw CtlFailure.badRequest(
      '${LibraryArchiveOps.keys.name} / ${LibraryArchiveOps.collections.name} '
      '至少给一个',
    );
  }
  final CtlLibraryLookup lookup = await CtlLibraryLookup(db).pinned();
  final MediaVisibility visibility = await lookup.visibility();
  final Set<String> uids = <String>{};
  for (final String raw in keys) {
    final LibraryCtlKey? key = LibraryCtlKey.tryParse(raw);
    if (key == null || key.store != LibraryCtlStore.video) {
      throw CtlFailure.badRequest('只能归档视频条目（video:<id>）：$raw');
    }
    await lookup.requireVideo(key.id);
    uids.add(key.id);
  }
  for (final String raw in collections) {
    final int? id = int.tryParse(raw);
    if (id == null) throw CtlFailure.badRequest('合集 id 必须是整数：$raw');
    if (await lookup.collection(id) == null) {
      throw CtlFailure.notFound('没有合集 $id');
    }
    for (final MediaCollectionItemRow m in await db.getCollectionItems(id)) {
      if (MediaKind.tryParse(m.mediaType) == MediaKind.video &&
          !visibility.hidesVideo(m.entryKey)) {
        uids.add(m.entryKey);
      }
    }
  }
  return uids.toList(growable: false);
}

String _wire(String uid) => LibraryCtlKey(LibraryCtlStore.video, uid).wire;

Map<String, Object?> _archiveJson(VideoArchiveResult r) => <String, Object?>{
  ...r.toJson(),
  'archived': <String>[for (final String uid in r.archived) _wire(uid)],
  if (r.alreadyArchived.isNotEmpty)
    'alreadyArchived': <String>[
      for (final String uid in r.alreadyArchived) _wire(uid),
    ],
  if (r.notArchivable.isNotEmpty)
    'notArchivable': <String>[
      for (final String uid in r.notArchivable) _wire(uid),
    ],
  if (r.filesRemain.isNotEmpty)
    'filesRemain': <String>[for (final String uid in r.filesRemain) _wire(uid)],
  if (r.inUse.isNotEmpty)
    'inUse': <Map<String, Object?>>[
      for (final MapEntry<String, VideoArchiveUse> e in r.inUse.entries)
        <String, Object?>{
          'entry': _wire(e.key),
          if (e.value.otherEntries.isNotEmpty)
            'otherEntries': <String>[
              for (final String uid in e.value.otherEntries) _wire(uid),
            ],
          if (e.value.musicTracks > 0) 'musicTracks': e.value.musicTracks,
        },
    ],
};

/// 撤销「取消归档」：按原时刻把标记放回。此刻已经又归档了（手动 / 别的撤销）的不动；
/// 本机原件回到了盘上的（文件回来、重新导入）不放回——那是之后的事实，不覆盖。
///
/// 那次连同步标记一起取消的（`sharedArchivedAt`），把「已归档」按原时刻重新同步出去；同步
/// 标记此刻已经又是「已归档」的（本机或别的设备后来又归档过）不动。
Future<OpUndoOutcome> _revertUnarchive(
  FushiDatabase db,
  Map<String, Object?> payload, {
  required Set<String> ownedFields,
}) async {
  if (!ownedFields.contains('archivedAt')) {
    return const OpUndoOutcome.superseded('凭据未覆盖 archivedAt 字段');
  }
  final Map<String, Object?> before =
      (payload['archivedAt'] as Map<Object?, Object?>?)
          ?.cast<String, Object?>() ??
      const <String, Object?>{};
  final Map<String, Object?> shared =
      (payload['sharedArchivedAt'] as Map<Object?, Object?>?)
          ?.cast<String, Object?>() ??
      const <String, Object?>{};
  if (before.isEmpty && shared.isEmpty) return const OpUndoOutcome.done();

  int restored = 0;
  final OpUndoOutcome outcome = await db.writeLockedTransaction(() async {
    final Map<String, VideoBookRow> rows = <String, VideoBookRow>{
      for (final VideoBookRow row in await VideoBookRepository(
        db,
      ).getByBookUids(before.keys))
        row.bookUid: row,
    };
    final Map<int, List<String>> byTime = <int, List<String>>{};
    final List<String> skipped = <String>[];
    for (final MapEntry<String, Object?> e in before.entries) {
      final VideoBookRow? row = rows[e.key];
      final int? at = (e.value as num?)?.toInt();
      if (row == null || at == null) {
        skipped.add(e.key);
        continue;
      }
      if (row.archivedAt != null) {
        if (row.archivedAt != at) skipped.add(e.key);
        continue;
      }
      if (await videoBookFilesOnDisk(row)) {
        skipped.add(e.key);
        continue;
      }
      (byTime[at] ??= <String>[]).add(e.key);
    }
    for (final MapEntry<int, List<String>> e in byTime.entries) {
      restored += await db.markVideoBooksArchived(e.value, e.key);
    }
    if (shared.isNotEmpty) {
      final Map<String, VideoArchiveMark> marks = await db.videoArchiveMarks();
      await db.shareVideoArchiveMarks(<String, int?>{
        for (final MapEntry<String, Object?> e in shared.entries)
          if (e.value case final num at
              when !(marks[e.key]?.isSharedArchived ?? false))
            e.key: at.toInt(),
      });
    }
    if (skipped.isEmpty) return const OpUndoOutcome.done();
    final String names = skipped.map(_wire).join('、');
    return restored == 0
        ? OpUndoOutcome.superseded('文件已回到盘上或条目状态已变更，没有再标归档：$names')
        : OpUndoOutcome.partial('这些文件已回到盘上或条目状态已变更，没有再标归档：$names');
  });
  if (restored > 0) db.notifyVideoLibraryChanged();
  return outcome;
}
