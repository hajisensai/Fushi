/// 「已移除的条目」列出 / 恢复两个操作的唯一实现，app 控制通道与服务端 admin 各按自己的声明
/// （[LibraryRemovedOpMount]）`bind`。数据与扫描侧的判据见 `source_dismissals.dart`。
///
/// 恢复可撤销：执行前记下要撤的标记，撤销时按原样放回；期间那个文件已经被扫描重新导入
/// （成员表里有了新的认领）的不动。
library;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/source_dismissals.dart';

/// 按 [mount] 这一面的声明绑定。[writeGate]：宿主对写操作的门（app 的只读库）。
List<FushiOp> buildLibraryRemovedOps(
  LibraryRemovedOpMount mount, {
  required FushiDatabase Function() database,
  CtlCallAvailability? writeGate,
}) => <FushiOp>[
  mount.list.bind(handler: (OpArgs args) => _list(database(), args)),
  mount.restore.bind(
    handler: (OpArgs args) async {
      final FushiDatabase db = database();
      final int source = await _sourceOf(db, args);
      final List<SourceEntryRow> restored = await db
          .restoreDismissedSourceEntries(
            source,
            args.strings(LibraryRemovedOps.restoreEntries),
          );
      return <String, Object?>{
        'source': source,
        'restored': <String>[
          for (final SourceEntryRow row in restored)
            if (row.sourceId == source) row.relPath,
        ],
      };
    },
    availabilityFor: writeGate,
    undo: OpUndo(
      ownedFields: const <String>{'marks'},
      // 恢复时本来就没有标记的，这次什么都没改。
      affectedFields: opUndoFieldsWhen(
        (Map<String, Object?> p) => (p['marks'] as List?)?.isNotEmpty ?? false,
        const <String>{'marks'},
      ),
      capture: (OpArgs args) async {
        final FushiDatabase db = database();
        return <String, Object?>{
          'marks': <Map<String, Object?>>[
            for (final SourceEntryRow row in await db.dismissedSourceEntriesAt(
              await _sourceOf(db, args),
              args.strings(LibraryRemovedOps.restoreEntries),
            ))
              row.toJson(),
          ],
        };
      },
      aroundRun: (Future<Object?> Function() run, Map<String, Object?> _) =>
          database().writeLockedTransaction(run),
      record: (OpArgs args, Map<String, Object?> before, Object? result) =>
          OpUndoRecord(
            payload: before,
            before: '${(before['marks'] as List?)?.length ?? 0} removed',
            after: 'restored',
          ),
      restore: ConditionalRestore((
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        final List<SourceEntryRow> marks = <SourceEntryRow>[
          for (final Object? row
              in payload['marks'] as List? ?? const <Object?>[])
            if (row is Map)
              SourceEntryRow.fromJson(Map<String, dynamic>.from(row)),
        ];
        final int put = await database().putBackDismissedSourceEntries(marks);
        if (put == marks.length) return const OpUndoOutcome.done();
        const String reason = 'already in the library again, or source removed';
        return put == 0
            ? const OpUndoOutcome.superseded(reason)
            : const OpUndoOutcome.partial(reason);
      }),
    ),
  ),
];

Future<int> _sourceOf(FushiDatabase db, OpArgs args) async {
  final int id = args.integer(LibraryRemovedOps.restoreSource)!;
  if (await db.getMediaSourceById(id) == null) {
    throw CtlFailure.notFound('no library source $id');
  }
  return id;
}

Future<Map<String, Object?>> _list(FushiDatabase db, OpArgs args) async {
  final int? only = args.integer(LibraryRemovedOps.listSource);
  if (only != null && await db.getMediaSourceById(only) == null) {
    throw CtlFailure.notFound('no library source $only');
  }
  final List<Map<String, Object?>> items = <Map<String, Object?>>[];
  int hidden = 0;
  for (final MediaSourceRow source in await db.getAllMediaSources()) {
    if (only != null && source.id != only) continue;
    final List<RemovedSourceItem> removed = await removedSourceItems(
      db,
      source.id,
    );
    if (source.isPrivate) {
      hidden += removed.length;
      continue;
    }
    for (final RemovedSourceItem item in removed) {
      items.add(<String, Object?>{
        'source': source.id,
        'sourceName': source.label,
        'root': source.rootPath,
        'kind': source.mediaKind,
        'title': item.title,
        'entries': item.relPaths,
        'removedAt': item.removedAt,
      });
    }
  }
  return <String, Object?>{
    'items': items,
    if (hidden > 0) 'privateHidden': hidden,
  };
}
