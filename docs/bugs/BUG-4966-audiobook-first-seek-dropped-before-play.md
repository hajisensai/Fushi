## BUG-4966 · 有声书刚打开时拖进度条拖不动，要先播一下才能拖
- **报告**：2026-11-21（应用内反馈 ymMpf0raAu 的附带诉求；拍板台 ymMpf0raAu 要求单独开 bug）
- **真实性**：✅ 真 bug（controller 单测复现：修前 4 条新用例全红）。根因：`AudiobookPlayerController.load` 用 `preload: false` 设源，平台到第一次 play 才载入，此前 `_player.duration` 为 null；`_seekWithinFile`（`fushi/lib/src/media/audiobook/audiobook_controller.dart`，原 `if (dur == null || dur.inMilliseconds <= 0) return;`）把这段时间的 seek 全部丢掉。40edec30e6 已让「有字幕书的整书进度条」绕开这道守卫（走带下标的 `_seekTo`），但仍漏三条入口：无字幕 / 无时长刻度的书拖进度条（`seekGlobalMs` 退回 `_seekWithinFile`）、±10 秒 / 跳过按钮（`seekRelative` 先按为 0 的 `duration` 夹成 0）、系统媒体控件的 seek（`seekMs`）。
- **[x] ①** — `_seekWithinFile`：时长未知且平台还没载入（`_platformAwaitingActivation`，与 `_beginActivationRestore` 共用同一判据）时照样下发；just_audio 的空闲播放器记下落点，首次 play 时作为 `initialPosition` 交给平台、由平台按真实时长收边（与恢复点同一条路）。平台已载入而时长未知时仍不下发。`seekRelative` 不再自己按 `duration` 夹，收边只在 `_seekWithinFile` 做一次。
- **[x] ②** — `fushi/test/media/audiobook/audiobook_controller_seek_test.dart`「平台载入前的 seek 保留到首次播放（BUG-4966）」：无字幕书 `seekGlobalMs`、`seekMs`、有 / 无字幕 `seekRelative`（从恢复点起算、下限 0），断言位置与首次激活的 `LoadRequest.initialPosition`。`audiobook_manual_seek_explicit_flag_test.dart` 的跳转序号断言改按契约（变没变）判：旧的「恰好 +1」靠这个 bug 把 seek 丢掉。
- **备注**：Windows / Android 真机复测原始失败路径待补（本机内存不够同时编 debug 包）。
  拍板台 ymMpf0raAu 的主体（书籍模式跳转记录进按钮布局）已在同一 PR 完成；本条单独跟踪。
