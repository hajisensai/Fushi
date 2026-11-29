/// 「这个方法会让媒体出声」的标记（架构重构 H6）。
///
/// 标在播放控制器（`VideoPlayerController`、`AudiobookPlayerController`、
/// `MusicPlayerEngine`、`MangaAudioPlaybackDriver` ……）里每个会开始 / 恢复播放的
/// 方法上——`play`、`togglePlayPause`、`playFromCue`、`playQueue` 之类，不论叫什么。
/// lint 规则 `fushi_playback_play_sites`（`packages/fushi_lints`）按解析出的方法
/// 认这个标记（含被覆写的声明），把 `fushi/lib/` 里每个调用点按「文件 × 方法」登记
/// 计数：替临时暂停续播的功能要走 `PlaybackHoldSet`，不许自己调这些方法。
///
/// 新增一个会出声的控制器方法必须标上它；漏标就等于给续播开了后门。
final class StartsPlayback {
  const StartsPlayback._();
}

/// 见 [StartsPlayback]。
const StartsPlayback startsPlayback = StartsPlayback._();
