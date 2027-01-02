/// 全屏歌词动画的每首主题：读歌词与现有主题、写主题。实现在 app
/// `fushi/lib/src/ops/ctl_music_lyrics_theme_routes.dart`（与应用内 AI 生成主题同一套校验、同一份
/// 每首存储），CLI 命令 `music lyrics-theme` / `music lyrics-theme-set` 在
/// `commands/music_commands.dart`，都引用这里的同一个对象。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class MusicLyricsThemeOps {
  static const String _pattern = '/api/admin/music/tracks/:uid/lyrics/theme';

  static const OpParam trackUid = OpParam.string(
    'uid',
    description:
        'Track uid (see `music tracks`, `music now`, or `music playlist-tracks`).',
    required: true,
    inPath: true,
  );

  static const OpParam theme = OpParam.object(
    'theme',
    description:
        'Theme in the shape music.lyrics.theme.get returns: {"light": '
        '{backgroundColor, primaryColor, accentColor, secondaryColor, name, '
        'description, wordColors: [{word, color}]}, "dark": {same keys}, '
        '"animationIntensity", "fontStyle", "lyricsIcons"}. Colours are '
        '#rrggbb only; every word must appear in the lyrics. Give this or '
        'clear.',
  );

  static const OpParam revision = OpParam.string(
    'revision',
    required: true,
    description:
        'The `revision` returned by music.lyrics.theme.get. When the theme was '
        'generated again, reverted or cleared after that, the write is '
        'refused with 409: read again first.',
  );

  static const OpParam clear = OpParam.boolean(
    'clear',
    description: 'Go back to the colours taken from the cover.',
  );

  static const OpParam dryRun = OpParam.boolean(
    'dryRun',
    description:
        'Only validate and return the theme as it would be stored, with the '
        'rejected values.',
  );

  static const OpSpec read = OpSpec(
    id: 'music.lyrics.theme.get',
    method: 'GET',
    pattern: _pattern,
    summary:
        'Read the lyrics of a track (the text word colours may use), its '
        'current theme for the full-screen lyrics animation (null = colours '
        'from the cover) with its `revision`, the allowed values and the '
        'contrast limits.',
    params: <OpParam>[trackUid],
  );

  static const OpSpec write = OpSpec(
    id: 'music.lyrics.theme.set',
    method: 'POST',
    pattern: _pattern,
    summary:
        'Set the theme of the full-screen lyrics animation for one track. '
        'Unreadable colours are replaced and words that are not in the lyrics '
        'are dropped; both are listed in the result, together with the new '
        '`revision`. Shown at once when the track is on screen.',
    risk: OpRisk.write,
    params: <OpParam>[trackUid, revision, theme, clear, dryRun],
  );
}
