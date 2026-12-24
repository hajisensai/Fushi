## BUG-6449 · 开着「图片模糊」时，歌词模式播放走过插图从不弹出
- **报告**：2026-12-24（用户：有声书歌词模式不自动放插图）
- **真实性**：✅ 真 bug，BUG-6250（f8dab23f993）引入的回归。`lyrics_illustrations.dart` 的 `isLocked` 在「图片模糊」开着时把所有未揭开的图都算锁定，`observe` 又要求 `!isLocked(previous + 1)` 才弹出，于是顺着播放走过的新插图永远不弹卡、不换封面、不按「图片暂停」停留。正文侧音频跨过插图会先揭开遮罩（`audiobook_bridge.dart` `__fushiRevealBlurredBetween`），两边语义不一致。
- **[x] ① 已修复** — `observe` 判定为顺着播放走过时，由 `_revealPlayedThrough` 揭开走过的全部插图并经 `onReveal` 回写（与正文共用 `revealed_images`），再弹出；拖进度跳过的、还没听到的仍遮着。
- **[x] ② 已加自动化测试** — `fushi/test/media/audiobook/lyrics_illustrations_test.dart`：模糊开着时顺播弹出 / 揭开 / 回写一次、提示点保留；跳读不弹且仍遮。原「全书开启插图模糊时不能从歌词缩略图泄漏」用例断言的正是错误行为，已改写。
- **备注**：未做真机复测。
