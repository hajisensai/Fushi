## BUG-6324 · 手机上保存复习卡片里的视频片段直接失败
- **报告**：2026-12-22（#5376 审查报告里的编号 6268；修复思路取自 #5421）
- **真实性**：✅ 真 bug（沿代码路径确认）。`fushi/lib/src/pages/implementations/srs/srs_media_actions.dart` 视频菜单的「保存视频」不分平台调 `FilePicker.platform.saveFile` 且不带 `bytes`，file_picker 在 Android / iOS 上直接抛 `ArgumentError`，用户只看到失败提示。
- **[x] ① 已修复** — 桌面照旧另存为；手机上交给系统分享面板（不把整段视频读进内存），面板弹出后不再误报「已保存」。
  按类盘点 `lib/` 下全部 `saveFile` 调用：其余不带 `bytes` 的都已有桌面判断，或入口本身只在桌面出现（galgame LunaHook 导出、加密音乐备份），没有第二处同类缺陷。
- **[x] ② 已加自动化测试** — `fushi/test/srs/srs_media_actions_test.dart`（Android / iOS / 桌面三条分流）；`fushi/test/tools/file_picker_discipline_guard_test.dart` 新守卫：不带 `bytes` 的 `saveFile` 必须在桌面判断之内或登记为仅桌面入口。
- **备注**：没有在真机上点过。
