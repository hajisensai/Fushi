## BUG-6924 · 切换配置后，已打开的视频页有五项设置仍停在开片时的值
- **报告**：2026-12-30（合入 PR #5903 时的审查发现，BUG-6399 的同类剩余）
- **真实性**：✅ 真 bug（读代码得出，未在真机复现）。`fushi/lib/src/pages/implementations/video_fushi_page.dart` 的 `_restorePagePlaybackPreferences` 只在开片时读一次 asbplayer 配置、控制栏布局、沉浸布局、自定义按钮绑定、窗口比例锁；`_onPlaybackPrefsChanged` 没有处理对应的键，所以播放中切换配置后这五项要重开视频才变。mpv 配置同样只在开片时交给播放器。
- **[x] ① 已修复** — 五项页面设置由 aeddf5b1da 收进 `_playbackPrefReaders` 按生效键刷新；mpv 配置与着色器启用集改成偏好一变就由 `_syncPlayerRenderPrefs` 下发给正在播的播放器，设置面板与切配置走同一条，首开载入期间变过也会补下发。
- **[x] ② 已加自动化测试** — `fushi/test/pages/video_profile_switch_test.dart`：「BUG-6399：起播时缓存的播放设置都跟着配置来回切换」（五项）与「BUG-6924：切配置时 mpv 配置下发给正在播的播放器」。
- **备注**：字幕外观、弹幕（样式、屏蔽词、总开关、在线匹配）和画面比例已由 BUG-6399 处理。HDR 输出是设备设置，不跟随配置。
