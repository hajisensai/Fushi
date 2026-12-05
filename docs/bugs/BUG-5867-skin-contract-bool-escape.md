## BUG-5867 · skin-contract-bool-escape
- **报告**：2026-12-05（第 5 批 O2 第二轮 o2-media 流自查，PR #4895）
- **真实性**：✅ 真（结构遗留，非用户可见错误）。O2 把 media 域的皮肤判据收进组件与页面契约（`FushiSkinContract`）后，几个契约仍对外暴露「是哪套皮肤」的布尔，调用点照旧按它分支：`fushi/lib/src/media/manga/reader/manga_reader_chrome.dart:334`、`:901`（`MangaChromePalette.apple`，全文件约 12 处）、`fushi/lib/src/media/downloads/download_task_browser.dart:773`（`DownloadPageSkin.addInToolbar`）、`fushi/lib/src/media/video/video_side_panel.dart:313` / `:419`、`video_control_layout_edit_overlay.dart:487`、`video_subtitle_jump_panel.dart:676`（`VideoPanelSkin.tintedPanel` / `headerDivider`、`VideoSubtitleJumpPanel.usesM3eColumn`），以及范围外的 `web_video_fushi_page.dart:3011`、`video_fushi/episode.part.dart:793`。`skin_branch_leak_ratchet_test` 只数顶层 / extension 的 bool 判据，契约实例上的布尔 getter 数不到，等于给页面留了一条不受棘轮约束的皮肤分支通道。
- **[ ] ① 未修复** — 根本方案：把这些分支各自收进契约方法（调用点拿结果 / 子树，不拿布尔），删掉布尔 getter；再给棘轮补「`FushiSkinContract` 实现类的 bool 成员也算判据」，让这类通道写不出来。波及漫画 chrome 全文件与视频播放页（范围外），留给下一轮 O2 / 对应页面拆分流。
- **[ ] ② 未加自动化测试** — 随①补棘轮规则。
- **备注**：第 5 批 o2-media 流（`arch/b5-o2-media`）登记。
