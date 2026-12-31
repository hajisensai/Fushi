/// 本地歌单的操作声明：列表排序（反馈 E6JyQQf6Qy）与歌单增删改、曲目（BUG-5123 第三批）。
/// 实现在 app `fushi/lib/src/ops/ctl_music_playlist_routes.dart`（`bind`，与曲库页「歌单」、歌单页
/// 同一组数据库方法），CLI 命令 `music playlist-…` 在 `commands/music_commands.dart`，都引用这里的
/// 同一个对象。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class MusicPlaylistOps {
  /// 路由根（与 `music.playlist.list` 同根）。
  static const String root = '/api/admin/music/playlists';

  static const OpParam sort = OpParam.string(
    'sort',
    description:
        'How the playlist list is sorted: name, created (newest first), '
        'updated (last modified first) or manual (the order the user dragged '
        'them into). Defaults to manual when `order` is given.',
    enumValues: <String>['name', 'created', 'updated', 'manual'],
  );

  static const OpParam order = OpParam.stringList(
    'order',
    description:
        'Playlist uids (see `music playlists`) in the wanted manual order. '
        'Playlists left out keep their relative order after these.',
  );

  static const OpSpec setOrder = OpSpec(
    id: 'music.playlist.sort',
    method: 'POST',
    pattern: '$root/sort',
    summary:
        'Choose how the local playlist list is sorted, or set its manual '
        'order. Only the order playlists are listed in changes; the tracks '
        'inside them do not.',
    risk: OpRisk.write,
    params: <OpParam>[sort, order],
  );

  static const OpParam uid = OpParam.string(
    'uid',
    description: 'Playlist uid from music.playlist.list.',
    required: true,
    inPath: true,
  );

  static const OpParam name = OpParam.string(
    'name',
    description: 'Playlist name. Two playlists may share a name.',
    required: true,
  );

  static const OpParam initialTracks = OpParam.stringList(
    'tracks',
    description:
        'Track uids (see music.track.list) the new playlist starts with, in '
        'order. Leave out for an empty playlist.',
  );

  static const OpParam tracks = OpParam.stringList(
    'tracks',
    description:
        'Track uids (see music.track.list) to append at the end, in order. A '
        'track already in the playlist is added again.',
    required: true,
  );

  static const OpParam removeEntries = OpParam.stringList(
    'entries',
    description:
        'Entry ids (entryId in music.playlist.tracks, not track uids: the '
        'same track can be listed twice) to take out of the playlist.',
    required: true,
  );

  static const OpParam orderEntries = OpParam.stringList(
    'entries',
    description:
        'Entry ids (entryId in music.playlist.tracks) in the wanted order. '
        'Entries left out keep their relative order after these.',
    required: true,
  );

  static const OpSpec listTracks = OpSpec(
    id: 'music.playlist.tracks',
    method: 'GET',
    pattern: '$root/:uid/tracks',
    summary:
        'Tracks of one local playlist in playlist order, each with the '
        'entryId used to remove or reorder it. Tracks this device cannot '
        'resolve are left out.',
    params: <OpParam>[uid],
  );

  static const OpParam filePath = OpParam.readPath(
    'path',
    description:
        'Absolute path of a local .m3u or .m3u8 file on the app device.',
    required: true,
  );

  static const OpSpec importFile = OpSpec(
    id: 'music.playlist.import',
    method: 'POST',
    pattern: '$root/import',
    summary:
        'Import a playlist snapshot using matching library tracks. Existing playlists are not overwritten. The snapshot does not follow file changes.',
    risk: OpRisk.write,
    params: <OpParam>[filePath],
  );

  static const OpSpec create = OpSpec(
    id: 'music.playlist.create',
    method: 'POST',
    pattern: root,
    summary: 'Create a local playlist, optionally with its first tracks.',
    risk: OpRisk.write,
    params: <OpParam>[name, initialTracks],
  );

  static const OpSpec rename = OpSpec(
    id: 'music.playlist.rename',
    method: 'POST',
    pattern: '$root/:uid/rename',
    summary: 'Rename a local playlist.',
    risk: OpRisk.write,
    params: <OpParam>[uid, name],
  );

  static const OpSpec delete = OpSpec(
    id: 'music.playlist.delete',
    method: 'DELETE',
    pattern: '$root/:uid',
    summary:
        'Delete a local playlist. The tracks stay in the library; undo brings '
        'the playlist back with its tracks and their order.',
    risk: OpRisk.write,
    params: <OpParam>[uid],
  );

  static const OpSpec addTracks = OpSpec(
    id: 'music.playlist.add-tracks',
    method: 'POST',
    pattern: '$root/:uid/tracks',
    summary: 'Append library tracks to a local playlist (not a smart one).',
    risk: OpRisk.write,
    params: <OpParam>[uid, tracks],
  );

  static const OpSpec removeTracks = OpSpec(
    id: 'music.playlist.remove-tracks',
    method: 'POST',
    pattern: '$root/:uid/tracks/remove',
    summary:
        'Take entries out of a local playlist (not a smart one). The tracks '
        'stay in the library.',
    risk: OpRisk.write,
    params: <OpParam>[uid, removeEntries],
  );

  static const OpSpec orderTracks = OpSpec(
    id: 'music.playlist.order-tracks',
    method: 'POST',
    pattern: '$root/:uid/tracks/order',
    summary: 'Reorder the tracks of a local playlist (not a smart one).',
    risk: OpRisk.write,
    params: <OpParam>[uid, orderEntries],
  );
}
