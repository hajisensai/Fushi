/// music 域：本地歌单（声明在 `packages/fushi_cli/lib/src/ops/specs/music_playlist_ops.dart`）。
///
/// - 列表的排序与手动次序（反馈 E6JyQQf6Qy）：与曲库页「歌单」顶栏的排序键、手动拖动同一组方法
///   （[switchMusicPlaylistSort] / `reorderMusicPlaylists`）；
/// - 新建 / 改名 / 删除、看曲目、加歌 / 移除 / 重排（BUG-5123 第三批）：与歌单页、曲目菜单同一组
///   数据库方法（`createMusicPlaylist` / `renameMusicPlaylist` / `deleteMusicPlaylist` /
///   `addMusicPlaylistEntries` / `removeMusicPlaylistEntries` / `reorderMusicPlaylist`）。
///
/// 都可撤销：记下前态与写下的样子，撤销时此刻仍是这次写下的样子才放回，否则算「之后又改过」。
library;

import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/music/music_library_data.dart';
import 'package:fushi/src/media/music/music_local_playlists.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/music/music_remote_tracks.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/music_ctl_privacy.dart';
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
  ..._buildPlaylistEditOps(database, gates),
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

// ── 歌单增删改与曲目 ─────────────────────────────────────────────────────

int _now() => DateTime.now().millisecondsSinceEpoch;

List<FushiOp> _buildPlaylistEditOps(
  FushiDatabase Function() database,
  OpGates gates,
) {
  final OpGate music = gates.module(ModuleId.music, kMusicModuleOffMessage);
  FushiOp write(OpSpec spec, OpHandler handler, _PlaylistField field) =>
      spec.bind(
        handler: handler,
        availability: music,
        availabilityFor: gates.writes,
        undo: _playlistUndo(database, field),
      );
  return <FushiOp>[
    MusicPlaylistOps.listTracks.bind(
      handler: (OpArgs args) async {
        final FushiDatabase db = database();
        final String uid = args.requiredText(MusicPlaylistOps.uid);
        return _playlistJson(db, await _requirePlaylist(db, uid));
      },
      availability: music,
    ),
    write(MusicPlaylistOps.importFile, (OpArgs args) async {
      final FushiDatabase db = database();
      final String path = p.normalize(
        args.requiredText(MusicPlaylistOps.filePath),
      );
      if (!p.isAbsolute(path) ||
          !kMusicPlaylistFileExtensions.any(
            (String ext) => p.extension(path).toLowerCase() == '.$ext',
          )) {
        throw const CtlFailure.badRequest('请指定 .m3u 或 .m3u8 文件的绝对路径');
      }
      await requireCtlMusicPaths(db, <String>[path]);
      final File file = File(path);
      if (!await file.exists()) throw CtlFailure.notFound('歌单文件不存在');
      final MusicPlaylistFile playlist;
      try {
        await requireCtlMusicPaths(db, <String>[
          await file.resolveSymbolicLinks(),
        ]);
        playlist = parseMusicPlaylistFile(
          await file.readAsBytes(),
          baseDir: p.dirname(path),
        );
      } on MusicScanWireError {
        throw const CtlFailure.badRequest('无法解析歌单文件');
      } on FileSystemException {
        throw const CtlFailure.badRequest('无法读取歌单文件');
      }
      return db.transaction(() async {
        final result = await importMusicPlaylistFileManually(
          db,
          path: path,
          file: playlist,
          now: _now(),
        );
        if (result.outcome == MusicPlaylistImportOutcome.imported) {
          final content = (await db.getMusicPlaylistContent(
            result.playlistUid,
          ))!;
          // 路径尾段也可能匹配到锁定曲目，整笔回滚，不把隐藏曲目写入可见歌单。
          final visibility = await MediaVisibility.load(db);
          if (content.entries.any(
            (e) => visibility.hidesMusicTrack(e.trackUid),
          )) {
            throw CtlFailure.notFound('歌单中有不可用的曲目');
          }
          _record(args, result.playlistUid, before: null, after: content);
        }
        return <String, Object?>{
          'outcome': result.outcome.name,
          if (result.outcome != MusicPlaylistImportOutcome.noMatches)
            'uid': result.playlistUid,
          'matched': result.matched,
        };
      });
    }, _PlaylistField.created),
    write(MusicPlaylistOps.create, (OpArgs args) async {
      final FushiDatabase db = database();
      final List<String> tracks = args.strings(MusicPlaylistOps.initialTracks);
      await _requireTracks(db, tracks);
      final MusicPlaylistRow row = await db.transaction(() async {
        final MusicPlaylistRow created = await db.createMusicPlaylist(
          args.requiredText(MusicPlaylistOps.name),
          at: _now(),
          trackUids: tracks,
        );
        _record(
          args,
          created.playlistUid,
          before: null,
          after: (await db.getMusicPlaylistContent(created.playlistUid))!,
        );
        return created;
      });
      return _playlistJson(db, row);
    }, _PlaylistField.created),
    write(
      MusicPlaylistOps.rename,
      (OpArgs args) => _edit(database(), args, smartToo: true, (
        FushiDatabase db,
        MusicPlaylistRow row,
      ) async {
        final String name = args.requiredText(MusicPlaylistOps.name);
        if (name == row.name) return;
        await db.renameMusicPlaylist(row.playlistUid, name, at: _now());
      }),
      _PlaylistField.name,
    ),
    write(MusicPlaylistOps.delete, (OpArgs args) async {
      final FushiDatabase db = database();
      final String uid = args.requiredText(MusicPlaylistOps.uid);
      return db.transaction(() async {
        final MusicPlaylistRow row = await _requirePlaylist(db, uid);
        final MusicPlaylistContent? before = await db.getMusicPlaylistContent(
          uid,
        );
        await db.deleteMusicPlaylist(uid, at: _now());
        _record(
          args,
          uid,
          before: before,
          after: (await db.getMusicPlaylistContent(uid))!,
        );
        return <String, Object?>{'uid': uid, 'name': row.name, 'deleted': true};
      });
    }, _PlaylistField.deleted),
    write(MusicPlaylistOps.addTracks, (OpArgs args) async {
      final List<String> tracks = args.strings(MusicPlaylistOps.tracks);
      if (tracks.isEmpty) {
        throw CtlFailure.badRequest('${MusicPlaylistOps.tracks.name} 是空的');
      }
      await _requireTracks(database(), tracks);
      return _edit(
        database(),
        args,
        (FushiDatabase db, MusicPlaylistRow row) =>
            db.addMusicPlaylistEntries(row.playlistUid, tracks, at: _now()),
      );
    }, _PlaylistField.entries),
    write(MusicPlaylistOps.removeTracks, (OpArgs args) async {
      final List<int> ids = await _requireEntries(
        database(),
        args,
        MusicPlaylistOps.removeEntries,
      );
      return _edit(
        database(),
        args,
        (FushiDatabase db, MusicPlaylistRow row) =>
            db.removeMusicPlaylistEntries(row.playlistUid, ids, at: _now()),
      );
    }, _PlaylistField.entries),
    write(MusicPlaylistOps.orderTracks, (OpArgs args) async {
      final List<int> ids = await _requireEntries(
        database(),
        args,
        MusicPlaylistOps.orderEntries,
      );
      return _edit(
        database(),
        args,
        (FushiDatabase db, MusicPlaylistRow row) =>
            db.reorderMusicPlaylist(row.playlistUid, ids, at: _now()),
      );
    }, _PlaylistField.entries),
  ];
}

Future<MusicPlaylistRow> _requirePlaylist(
  FushiDatabase db,
  String uid, {
  bool smartToo = true,
}) async {
  final MusicPlaylistRow? row = await db.getMusicPlaylist(uid);
  if (row == null) throw CtlFailure.notFound('没有歌单 $uid（见 music playlists）');
  if (!smartToo && row.rulesJson != null) {
    throw CtlFailure(
      409,
      'smart_playlist',
      '「${row.name}」是智能歌单，曲目由规则决定，不能手工加歌 / 移除 / 重排',
    );
  }
  return row;
}

/// 改一张已有的歌单：核对、写入、记撤销凭据在同一事务里，凭据对得上这次写入。
Future<Map<String, Object?>> _edit(
  FushiDatabase db,
  OpArgs args,
  Future<void> Function(FushiDatabase db, MusicPlaylistRow row) write, {
  bool smartToo = false,
}) async {
  final String uid = args.requiredText(MusicPlaylistOps.uid);
  await db.transaction(() async {
    final MusicPlaylistRow row = await _requirePlaylist(
      db,
      uid,
      smartToo: smartToo,
    );
    final MusicPlaylistContent? before = await db.getMusicPlaylistContent(uid);
    await write(db, row);
    _record(
      args,
      uid,
      before: before,
      after: (await db.getMusicPlaylistContent(uid))!,
    );
  });
  return _playlistJson(db, await _requirePlaylist(db, uid));
}

/// 控制通道看得见的曲目：上锁（未解锁）专辑 / 来源 / 插件里的不在里面。
Future<List<MusicPlaylistItem>> _visibleItems(
  FushiDatabase db,
  String playlistUid,
) async {
  final MediaVisibility visibility = await MediaVisibility.load(db);
  return <MusicPlaylistItem>[
    for (final MusicPlaylistItem i in await loadMusicPlaylistItems(
      db,
      playlistUid,
      hiddenTrack: visibility.hidesMusicTrack,
    ))
      if (!visibility.hidesMusicEntry(i.entry)) i,
  ];
}

/// [uids] 都得是曲库里看得见的本地曲目，或已登记过的远程曲目；否则 404（歌单条目不引用查不到
/// 的曲目）。
Future<void> _requireTracks(FushiDatabase db, List<String> uids) async {
  if (uids.isEmpty) return;
  final MediaVisibility visibility = await MediaVisibility.load(db);
  final Map<String, MusicTrackRow> local = await db.listMusicTracksByUid(uids);
  final Set<String> known = <String>{
    for (final MusicTrackRow t in local.values)
      if (t.deletedAt == null) t.trackUid,
    for (final MusicRemoteEntry e in await musicRemoteEntriesOf(
      (await db.listMusicRemoteTracks(uids)).values,
      online: musicRemoteTracksAvailable,
    ))
      if (!visibility.hidesMusicEntry(e)) e.trackUid,
  };
  for (final String uid in uids) {
    if (!known.contains(uid) || visibility.hidesMusicTrack(uid)) {
      throw CtlFailure.notFound('曲库里没有曲目 $uid（见 music tracks）');
    }
  }
}

/// 条目 id 参数：整数、不重复、都在这张歌单里（`music.playlist.tracks` 列得出来的）。
Future<List<int>> _requireEntries(
  FushiDatabase db,
  OpArgs args,
  OpParam param,
) async {
  final String uid = args.requiredText(MusicPlaylistOps.uid);
  final List<int> ids = <int>[
    for (final String raw in args.strings(param))
      int.tryParse(raw) ??
          (throw CtlFailure.badRequest('${param.name} 要条目 id（整数）：$raw')),
  ];
  if (ids.isEmpty) throw CtlFailure.badRequest('${param.name} 是空的');
  if (ids.toSet().length != ids.length) {
    throw CtlFailure.badRequest('${param.name} 里有重复的条目 id');
  }
  await _requirePlaylist(db, uid, smartToo: false);
  final Set<int> known = <int>{
    for (final MusicPlaylistItem i in await _visibleItems(db, uid)) i.entryId,
  };
  for (final int id in ids) {
    if (!known.contains(id)) {
      throw CtlFailure.notFound('歌单里没有条目 $id（见 music playlist-tracks）');
    }
  }
  return ids;
}

Future<Map<String, Object?>> _playlistJson(
  FushiDatabase db,
  MusicPlaylistRow row,
) async => <String, Object?>{
  'uid': row.playlistUid,
  'name': row.name,
  'smart': row.rulesJson != null,
  'tracks': <Object?>[
    for (final MusicPlaylistItem i in await _visibleItems(db, row.playlistUid))
      <String, Object?>{
        'entryId': i.entryId,
        'uid': i.entry.trackUid,
        'title': i.entry.title,
        if (i.entry.artist != null) 'artist': i.entry.artist,
        if (i.entry.durationMs != null) 'durationMs': i.entry.durationMs,
        if (i.entry case MusicRemoteEntry(:final MusicRemoteTrackRow track))
          'remote': track.kind,
      },
  ],
};

// ── 歌单撤销 ────────────────────────────────────────────────────────────

/// 一次操作拥有歌单的哪一块；撤销只核对、只放回这一块。
enum _PlaylistField { created, name, deleted, entries }

/// 条目序列的摘要（曲目 + 入列时刻，按次序）。不含条目 id：它是本机自增 id，备份合并会重发。
String _entriesDigest(List<MusicPlaylistEntryRow> entries) => sha256
    .convert(
      utf8.encode(
        jsonEncode(<Object?>[
          for (final MusicPlaylistEntryRow e in entries)
            <Object?>[e.trackUid, e.addedAt],
        ]),
      ),
    )
    .toString();

/// 前态与写下的样子记进这次调用的撤销回执；不要撤销凭据的调用（HTTP 直连）没有回执。
void _record(
  OpArgs args,
  String uid, {
  required MusicPlaylistContent? before,
  required MusicPlaylistContent after,
}) {
  final Map<String, Object?>? receipt = args.undoReceipt?.data;
  if (receipt == null) return;
  receipt['uid'] = uid;
  receipt['before'] = before == null
      ? null
      : <String, Object?>{
          'name': before.name,
          'entries': <Object?>[
            for (final MusicPlaylistEntryRow e in before.entries)
              <Object?>[e.id, e.trackUid, e.addedAt],
          ],
        };
  receipt['after'] = <String, Object?>{
    'name': after.name,
    'deletedAt': after.deletedAt,
    'entries': _entriesDigest(after.entries),
  };
  receipt['changed'] =
      before == null ||
      before.name != after.name ||
      before.deletedAt != after.deletedAt ||
      _entriesDigest(before.entries) != _entriesDigest(after.entries);
}

OpUndo _playlistUndo(FushiDatabase Function() database, _PlaylistField field) =>
    opCustomUndo(
      ownedFields: <String>{field.name},
      payloadOf: (CtlCall call, Map<String, Object?> _, Object? _) =>
          <String, Object?>{...call.undoReceipt!.data},
      affectedFields: opUndoFieldsWhen(
        (Map<String, Object?> p) => p['changed'] == true,
        <String>{field.name},
      ),
      describe: (Map<String, Object?> p) => switch (p['after']) {
        {'name': final String name} => 'playlist $name',
        _ => null,
      },
      restore: ConditionalRestore(
        (Map<String, Object?> payload, Set<String> fields) =>
            _restorePlaylist(database(), payload, field, fields),
      ),
    );

Future<OpUndoOutcome> _restorePlaylist(
  FushiDatabase db,
  Map<String, Object?> payload,
  _PlaylistField field,
  Set<String> fields,
) async {
  final Object? uid = payload['uid'];
  final Object? before = payload['before'], after = payload['after'];
  if (uid is! String ||
      after is! Map ||
      !fields.contains(field.name) ||
      (field != _PlaylistField.created && before is! Map)) {
    return const OpUndoOutcome.failed('撤销载荷不完整');
  }
  bool sameEntries(MusicPlaylistContent c) =>
      _entriesDigest(c.entries) == after['entries'];
  final Map<Object?, Object?> old = before is Map
      ? before
      : const <Object?, Object?>{};
  List<MusicPlaylistEntryRow> oldEntries() => <MusicPlaylistEntryRow>[
    for (final (int i, Object? raw)
        in (old['entries']! as List<Object?>).indexed)
      if (raw case [final int id, final String trackUid, final int addedAt])
        MusicPlaylistEntryRow(
          id: id,
          playlistUid: uid,
          trackUid: trackUid,
          position: i,
          addedAt: addedAt,
        ),
  ];
  final bool restored = switch (field) {
    // 新建的撤销就是删掉它（与界面删歌单同一方法，留墓碑：它可能已经同步出去了）。之后改过名、
    // 加过歌就不删。
    _PlaylistField.created => await db.transaction(() async {
      final MusicPlaylistRow? row = await db.getMusicPlaylist(uid);
      final MusicPlaylistContent? now = await db.getMusicPlaylistContent(uid);
      if (row == null ||
          now == null ||
          now.name != after['name'] ||
          !sameEntries(now)) {
        return false;
      }
      final int at = _now();
      await db.deleteMusicPlaylist(
        uid,
        at: at > row.updatedAt ? at : row.updatedAt + 1,
      );
      return true;
    }),
    _PlaylistField.name => await db.restoreMusicPlaylistContent(
      uid,
      unchanged: (MusicPlaylistContent c) =>
          c.deletedAt == null && c.name == after['name'],
      name: old['name']! as String,
      at: _now(),
    ),
    _PlaylistField.deleted => await db.restoreMusicPlaylistContent(
      uid,
      unchanged: (MusicPlaylistContent c) =>
          c.deletedAt != null && c.deletedAt == after['deletedAt'],
      undelete: true,
      entries: oldEntries(),
      at: _now(),
    ),
    _PlaylistField.entries => await db.restoreMusicPlaylistContent(
      uid,
      unchanged: (MusicPlaylistContent c) =>
          c.deletedAt == null && sameEntries(c),
      entries: oldEntries(),
      at: _now(),
    ),
  };
  return restored
      ? const OpUndoOutcome.done()
      : const OpUndoOutcome.superseded('歌单之后又改过（或已删），没有放回');
}
