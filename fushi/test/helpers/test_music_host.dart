import 'package:fushi/src/media/music/lyrics/music_lyrics_live.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart';
import 'package:fushi/src/media/music/music_session.dart';
import 'package:fushi/src/media/music/music_study_tracker.dart';
import 'package:fushi_music/fushi_music.dart' show MusicPluginManager;
import 'package:fushi/src/models/music_host.dart';

/// 音乐页测试用的 [MusicHost]：给了哪个工厂就用测试自建的那一份（会话 / 插件管理器 /
/// 歌词服务 / 当前行 / 学习统计），没给的照常走真实实现。测试替身 AppModel 覆写
/// `createMusicHost()` 返回它。工厂按首次访问求值，可以引用替身里的 `late final` 字段。
class TestMusicHost extends MusicHost {
  TestMusicHost(
    super.context, {
    MusicSession Function()? session,
    MusicPluginManager Function()? pluginManager,
    MusicLyricsService Function()? lyrics,
    MusicLyricsLive Function()? lyricsLive,
    MusicStudyTracker Function()? study,
  }) : _session = session,
       _pluginManager = pluginManager,
       _lyrics = lyrics,
       _lyricsLive = lyricsLive,
       _study = study;

  final MusicSession Function()? _session;
  final MusicPluginManager Function()? _pluginManager;
  final MusicLyricsService Function()? _lyrics;
  final MusicLyricsLive Function()? _lyricsLive;
  final MusicStudyTracker Function()? _study;

  @override
  MusicSession get musicSession => _session?.call() ?? super.musicSession;

  @override
  MusicPluginManager get musicPluginManager =>
      _pluginManager?.call() ?? super.musicPluginManager;

  @override
  MusicLyricsService get musicLyrics => _lyrics?.call() ?? super.musicLyrics;

  @override
  MusicLyricsLive get musicLyricsLive =>
      _lyricsLive?.call() ?? super.musicLyricsLive;

  @override
  MusicStudyTracker get musicStudy => _study?.call() ?? super.musicStudy;
}
