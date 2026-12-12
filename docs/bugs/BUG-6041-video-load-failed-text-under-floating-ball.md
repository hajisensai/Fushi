## BUG-6041 · video-load-failed-text-under-floating-ball
- **报告**：2026-12-11（反馈 MYzHRNXJXN，iOS 横屏）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/pages/implementations/video_fushi_page.dart` `_buildFailedBody`（居中正文只有 `Padding(all 24)`，无 SafeArea、不让出全局悬浮球占位；球只停靠左 / 右边，展开后按钮竖排在边缘，压在失败原因文字尾部）。同类：`_buildMissingResourceBody`、`video_loading_overlay.dart`。截图里文字并未被裁切，是被球盖住；「不可用条目置灰」是功能建议，另议。
- **[x] ① 已修复** — 新增 `floating_ball/floating_ball_lane.dart`（`FloatingBallLane` + `kFloatingBallLaneWidth` = 最大球径 + 边距，两侧让出并含 SafeArea），三处居中正文统一套用。
- **[x] ② 已加自动化测试** — `fushi/test/floating_ball/floating_ball_lane_test.dart`（布局断言 + 源码守卫）。
- **备注**：球开「显示标签」时标签最宽 200，不在车道内（标签在球内侧，仅展开时出现），未处理。
