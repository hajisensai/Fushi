/// 本地歌单列表排序的操作声明（反馈 E6JyQQf6Qy）。实现在 app
/// `fushi/lib/src/ops/ctl_music_playlist_routes.dart`（`bind`，与曲库页「歌单」顶栏的排序键、
/// 手动拖动同一组方法），CLI 命令 `music playlist-sort` 在 `commands/music_commands.dart`，
/// 都引用这里的同一个对象。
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
}
