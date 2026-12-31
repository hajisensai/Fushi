/// 插件音源的界面文案（来源标签、能力名、错误文字）：本机装的与经互联中继的插件共用。
library;

import 'package:fushi_engine/media/music/lyrics/music_lyrics_sources.dart'
    show MusicLyricsSource;
import 'package:fushi_music/fushi_music.dart';

import 'package:fushi/i18n/strings.g.dart';

/// 选来源面板里一份歌词候选的标题：插件来源（标签是插件 id）标出是平台曲目自带歌词
/// （`lyrics` 能力）还是歌词插件按标题 / 艺人搜到的（`lyricsSearch` 能力）——同一个插件
/// 两种能力都有时，两份候选靠这个区分。
String musicLyricsCandidateTitle(String source, String label) {
  if (source == MusicLyricsSource.asr) return t.music_lyrics_source_asr;
  if (source == MusicLyricsSource.userPrevious) {
    return t.music_lyrics_source_previous;
  }
  if (source == MusicLyricsSource.server) return t.music_lyrics_source_server;
  if (MusicLyricsSource.isPlugin(source)) {
    return '$label · ${musicPluginCapabilityLabel('lyrics')}';
  }
  if (MusicLyricsSource.isLyricsPlugin(source)) {
    return '$label · ${musicPluginCapabilityLabel('lyricsSearch')}';
  }
  return label;
}

/// 在线搜索候选（`MusicLyricsService.searchOnline`）出自哪个来源：LRCLIB 或歌词插件 id。
String musicLyricsOnlineSourceName(String source) {
  if (source == MusicLyricsSource.lrclib) return 'LRCLIB';
  return MusicLyricsSource.lyricsPluginIdOf(source) ?? source;
}

/// 能力 → 用户看得懂的名字。
String musicPluginCapabilityLabel(String capability) => switch (capability) {
  'search' => t.music_plugins_cap_search,
  'album' => t.music_section_albums,
  'playlist' => t.music_section_playlists,
  'artist' => t.music_section_artists,
  'stream' => t.music_plugins_cap_stream,
  'lyrics' => t.music_plugins_cap_lyrics,
  'lyricsSearch' || 'lyricsFetch' => t.music_plugins_cap_lyrics_search,
  _ => capability,
};

/// 插件错误给用户看的部分（宿主已截成第一行；这里兜住非插件异常的多行文本）。
String musicPluginErrorText(Object error) => musicPluginErrorSummary(
  error is MusicPluginException ? error.message : '$error',
);
