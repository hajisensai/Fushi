/// native/fushi_music（Rust 音乐胖核心）的 FFI 绑定：曲库扫描 / 标签 / CUE 拆轨 / 内容派生 uid，
/// 歌词全格式解析 → 统一时间轴（[LyricTimeline]），以及在线音源插件的使用面（[MusicPluginManager]：清单 / 曲目模型、
/// 类型化能力调用、结果缓存、互联中继接口）。在本机安装并运行插件的部分是商店受限实现，单独在
/// `music_plugin_host.dart`，不从这里导出。
/// 硬依赖、没有 Dart 回退：库或符号缺失时抛 [NativeLibraryUnavailableError]。
library;

export 'src/audio_cd.dart';
export 'src/audio_fingerprint.dart';
export 'src/fushi_music_library.dart';
export 'src/lyric_timeline.dart';
export 'src/lyrics_ffi.dart';
export 'src/music_playlist_file.dart';
export 'src/music_scanner.dart';
export 'src/music_tag_fields.dart';
export 'src/plugin_client/plugin_manager.dart';
export 'src/plugin_client/plugin_models.dart';
export 'src/plugin_client/plugin_pager.dart';
export 'src/plugin_client/plugin_result_cache.dart';
export 'src/plugin_client/plugin_runtime.dart';
export 'src/plugin_client/plugin_source.dart';
export 'src/scan_wire.dart';
