/// music 域：本地歌单列表的排序与手动次序（反馈 E6JyQQf6Qy；声明在
/// `packages/fushi_cli/lib/src/ops/specs/music_playlist_ops.dart`）。
///
/// 与曲库页「歌单」顶栏的排序键、手动拖动同一组方法（[switchMusicPlaylistSort] /
/// `reorderMusicPlaylists`）。可撤销：执行前记下排序与手动次序，撤销时两者此刻仍是这次写下的
/// 样子才放回，否则算「之后又改过」。
library;

import 'package:collection/collection.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';

import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/op_context.dart';

/// 歌单列表的 JSON 行（`music.playlist.list` 与本操作共用）。
List<Object?> musicPlaylistsJson(List<MusicPlaylistRow> rows) => <Object?>[
  for (final MusicPlaylistRow p in rows)
    <String, Object?>{
      'uid': p.playlistUid,
      'name': p.name,
      'smart': p.rulesJson != null,
      'createdAt': p.createdAt,
      'updatedAt': p.updatedAt,
    },
];

List<FushiOp> buildMusicPlaylistOps(OpContext context) =>
    buildMusicPlaylistOpsFor(
      database: () => context.appModel.database,
      writeSort: (MusicPlaylistSort sort) =>
          MusicPreferences(context.preferences).setMusicPlaylistSort(sort),
      gates: context.gates,
    );

/// 操作本体：依赖按回调注入（测试给真库、不起 app）。
List<FushiOp> buildMusicPlaylistOpsFor({
  required FushiDatabase Function() database,
  required Future<void> Function(MusicPlaylistSort sort) writeSort,
  required OpGates gates,
}) => <FushiOp>[
  MusicPlaylistOps.setOrder.bind(
    handler: (OpArgs args) async {
      final FushiDatabase db = database();
      final List<String> order = args.strings(MusicPlaylistOps.order);
      final String? wire = args.text(MusicPlaylistOps.sort);
      if (order.isEmpty && wire == null) {
        throw CtlFailure.badRequest(
          '${MusicPlaylistOps.sort.name} / ${MusicPlaylistOps.order.name} 至少给一个',
        );
      }
      final MusicPlaylistSort sort = wire == null
          ? MusicPlaylistSort.manual
          : MusicPlaylistSort.fromWire(wire);
      if (order.isNotEmpty && sort != MusicPlaylistSort.manual) {
        throw CtlFailure.badRequest(
          '给了 ${MusicPlaylistOps.order.name} 时排序只能是 manual',
        );
      }
      final int at = DateTime.now().millisecondsSinceEpoch;
      if (order.isNotEmpty) {
        final Set<String> known = <String>{
          for (final MusicPlaylistRow p in await db.listMusicPlaylists())
            p.playlistUid,
        };
        for (final String uid in order) {
          if (!known.contains(uid)) throw CtlFailure.notFound('没有歌单 $uid');
        }
        await db.reorderMusicPlaylists(order, at: at);
      }
      await switchMusicPlaylistSort(
        db,
        current: await readMusicPlaylistSort(db),
        next: sort,
        at: at,
        write: writeSort,
      );
      return <String, Object?>{
        ...await _state(db),
        'playlists': musicPlaylistsJson(await listMusicPlaylistsSorted(db)),
      };
    },
    availability: gates.module(ModuleId.music, kMusicModuleOffMessage),
    availabilityFor: gates.writes,
    undo: OpUndo(
      capture: (OpArgs args) async => _state(database()),
      record: (OpArgs args, Map<String, Object?> before, Object? result) {
        final Map<Object?, Object?> after = result is Map
            ? result
            : const <Object?, Object?>{};
        return OpUndoRecord(
          payload: <String, Object?>{
            'before': before,
            'after': <String, Object?>{
              'sort': after['sort'],
              'manualOrder': after['manualOrder'],
            },
          },
          before: '${before['sort']}',
          after: '${after['sort']}',
        );
      },
      ownedFields: const <String>{'sort', 'manualOrder'},
      restore: ConditionalRestore(
        (Map<String, Object?> payload, Set<String> fields) =>
            _restore(database(), payload, fields, writeSort),
      ),
    ),
  ),
];

/// 此刻的排序与手动次序（撤销凭据的形状）；没有一个歌单排过时次序是空表。
Future<Map<String, Object?>> _state(FushiDatabase db) async {
  final List<MusicPlaylistRow> rows = sortMusicPlaylists(
    await db.listMusicPlaylists(),
    MusicPlaylistSort.manual,
  );
  return <String, Object?>{
    'sort': (await readMusicPlaylistSort(db)).wire,
    'manualOrder': <String>[
      if (rows.any((MusicPlaylistRow p) => p.sortOrder != null))
        for (final MusicPlaylistRow p in rows) p.playlistUid,
    ],
  };
}

Future<OpUndoOutcome> _restore(
  FushiDatabase db,
  Map<String, Object?> payload,
  Set<String> fields,
  Future<void> Function(MusicPlaylistSort sort) writeSort,
) async {
  final Object? before = payload['before'], after = payload['after'];
  if (before is! Map || after is! Map) {
    return const OpUndoOutcome.failed('撤销载荷不完整');
  }
  if (!fields.containsAll(const <String>{'sort', 'manualOrder'}) ||
      !const DeepCollectionEquality().equals(await _state(db), after)) {
    return const OpUndoOutcome.superseded('歌单次序之后又改过，没有放回');
  }
  final List<String> order = (before['manualOrder']! as List<Object?>)
      .cast<String>();
  if (order.isNotEmpty) {
    await db.reorderMusicPlaylists(
      order,
      at: DateTime.now().millisecondsSinceEpoch,
    );
  }
  await writeSort(MusicPlaylistSort.fromWire(before['sort'] as String?));
  return const OpUndoOutcome.done();
}
