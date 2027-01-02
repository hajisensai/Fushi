## BUG-7127 · 视频全屏制卡时「制卡中」跑到左下角，还比结果卡大一号
- **报告**：2027-01-02（用户截图）
- **真实性**：✅ 真 bug。视频全屏是推到根导航上的另一条不透明路由（`video_fushi/fullscreen.part.dart` `_pushNeutralizedVideoFullscreen`），OSD 跟着画面画在那条路由里；而提示宿主的前台判据 `fushi_mine_notice_stack.dart` `_mineNoticeHostOnTop` 只看视频页自己的路由（`isCurrent` + `TickerMode`），全屏时恒为假。凡是经 `FushiToast` 发出的提示于是落到屏幕左下角的全局大卡。BUG-7039 起「制卡中」改由弹窗经 `FushiToast` 发，这个旧漏洞才在每次制卡时露出来：「制卡中」在左下角大卡，结果在左上角小卡，两张不在同一个队列里，也不能原地变成结果。
- **[x] ① 已修复** — `MineNoticeHostState` 加 `mineNoticeSurfaceRoute`：页面把画面搬到别的路由时报出那条路由，前台判据改看它；视频页报全屏路由。全屏上再开对话框仍照旧让位。同时 `FushiToast.dismissPendingMine` 改为在所有宿主里收「制卡中」，页面中途被对话框盖住时不再漏收。
- **[x] ② 已加自动化测试** — `fushi/test/utils/misc/mine_notice_host_test.dart`（真实路由栈：全屏路由接管、其上开对话框让位、让位期间收尾、退出全屏；视频页接线守卫）
- **备注**：未在真机全屏播放里复测。
