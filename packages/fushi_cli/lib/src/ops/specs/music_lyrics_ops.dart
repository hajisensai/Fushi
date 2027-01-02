/// 音乐歌词「在线搜索 + 选用一份」的操作声明（BUG-5123 第三批）。实现在 app
/// `fushi/lib/src/ops/ctl_music_lyrics_routes.dart`（与歌词页「搜索在线歌词」同一个服务的
/// `searchOnline` / `choose`），CLI 命令 `music lyrics-search` / `music lyrics-apply` 在
/// `commands/music_commands.dart`。
///
/// 只选来源，不改歌词文本：另做音乐歌词编辑界面在功能黑名单里（`docs/agent/feature-blacklist.md`）。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class MusicLyricsOps {
  static const String _root = '/api/admin/music/tracks/:uid/lyrics';

  static const OpParam uid = OpParam.string(
    'uid',
    description:
        'Track uid from music.track.list, music.player.status, or '
        'music.playlist.tracks.',
    required: true,
    inPath: true,
  );

  static const OpParam title = OpParam.string(
    'title',
    description:
        "Song title to search for instead of the track's own title. Give "
        'music.lyrics.apply the same value.',
  );

  static const OpParam artist = OpParam(
    'artist',
    OpParamType.string,
    description:
        "Artist to search for instead of the track's own artist; an empty "
        'string searches by title only. Give music.lyrics.apply the same '
        'value.',
    blankIsValue: true,
  );

  static const OpParam candidate = OpParam.string(
    'candidate',
    description:
        'Candidate id from music.lyrics.search. It names the source and the '
        'exact lyrics text, so what gets applied is what was listed.',
    required: true,
  );

  static const OpSpec search = OpSpec(
    id: 'music.lyrics.search',
    method: 'GET',
    pattern: '$_root/search',
    summary:
        'Search the enabled online lyrics sources (LRCLIB and lyrics plugins) '
        'for a library track. Returns candidates with a short preview; '
        'nothing is saved.',
    params: <OpParam>[uid, title, artist],
  );

  static const OpSpec apply = OpSpec(
    id: 'music.lyrics.apply',
    method: 'POST',
    pattern: '$_root/apply',
    summary:
        'Use one of the music.lyrics.search candidates as the lyrics of a '
        'track, replacing the lyrics chosen for it before. Undo restores the '
        'previous choice.',
    risk: OpRisk.write,
    params: <OpParam>[uid, candidate, title, artist],
  );
}
