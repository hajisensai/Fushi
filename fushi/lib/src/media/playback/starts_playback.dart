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

/// 出声开关：标在会出声的方法（带 [startsPlayback] 的，或私有 helper）的 bool 命名
/// 形参上，表示「只有这个形参为真时这次调用才出声」（`openPair(play: …)`）。
/// `fushi_playback_play_sites` 据此把开关关着的调用（实参是 `false`、或原样传下去的
/// [playIntentState]）判成不出声；其余实参照常计数。
final class PlaybackGate {
  const PlaybackGate._();
}

/// 见 [PlaybackGate]。
const PlaybackGate playbackGate = PlaybackGate._();

/// 标在 bool 字段 / getter 上：它就是这个播放器当前的播放意图（在播，或正要播）。
/// 把它原样传给 [playbackGate] 形参只是保持现状（停着的仍停着），不会让停着的媒体
/// 出声，所以不算出声调用点。只标真正跟着播放态走的状态。
final class PlayIntentState {
  const PlayIntentState._();
}

/// 见 [PlayIntentState]。
const PlayIntentState playIntentState = PlayIntentState._();
