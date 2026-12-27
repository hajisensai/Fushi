## BUG-6490 · 聊天回放里查词制卡，句子写成了当时的字幕
- **报告**：2026-12-25（用户：反馈 riEwJuzcZl，看 YouTube 直播回放时从聊天栏查词制卡）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/video_fushi/live_chat.part.dart` 的 `_handleLiveChatLookup` 以 `overrideCue` 传入那一刻的字幕当音画锚点，页面没有记下「被查文字不是这条字幕」。制卡处只能猜：网页档 `web_source.part.dart` 的 `_onWebMineEntry` 在字段没有句子时（弹窗 payload 从不带）写 `cue.text`，`cueSentence` 也写 `cue.text`；覆盖路径句子为空；本机播放器 `lookup_mining.part.dart` 的 `_resolveVideoMiningRange` 的 `cueSentence` 取锚点字幕。
- **[x] ① 已修复** — 查词时同时记 `VideoLookupTextOrigin`（字幕 / 聊天），句子只由 `resolveVideoMiningText` 一处取；网页档直裁、入队、只写字段、覆盖与网页播放器页都改走它，并共用一份 `WebVideoMineSnapshot`。同类一并补齐：顶栏「复制」在聊天查词时复制聊天；网页档制卡此前丢掉「上 N 句 / 下 N 句」、不加首尾留白、重放定位漏算字幕延迟；重放落卡不读本次覆盖项（「不要音频 / 不要图片」无效）。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/video_mining_text_test.dart`（取句、直裁 payload、入队行、接线）。
- **备注**：`{primary-subtitle}` / `{secondary-subtitle}` 仍按时间窗取字幕原文，不随聊天查词改变。
