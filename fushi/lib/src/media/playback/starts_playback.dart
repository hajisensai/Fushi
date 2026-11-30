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
/// `fushi_playback_play_sites` 据此把开关关着的调用（实参的每个值来源是 `false`、或
/// 本对象原样传下去的 [playIntentState]）判成不出声；其余实参照常计数。
final class PlaybackGate {
  const PlaybackGate._();
}

/// 见 [PlaybackGate]。
const PlaybackGate playbackGate = PlaybackGate._();

/// 标在 bool 字段 / getter 上：它就是这个播放器当前的播放意图（在播，或正要播）。
/// 同一个播放器（本库、本对象）把它原样传给 [playbackGate] 形参只是保持现状（停着的
/// 仍停着），不会让停着的媒体出声，所以不算出声调用点。
///
/// 只标真正跟着播放态走的状态，且这一点由 `fushi_playback_play_sites` 核实、不靠
/// 自觉：被标字段的每次写入要么写 false / 自己的播放意图 / 所在调用自己的出声开关 /
/// 播放器报的状态，要么写在一次确定出声之后（开关为真的分支里、出声调用之后）；被标
/// getter 只能由这些组成。「正在打开 / 取流」这类不分出不出声的状态不是播放意图。
final class PlayIntentState {
  const PlayIntentState._();
}

/// 见 [PlayIntentState]。
const PlayIntentState playIntentState = PlayIntentState._();
