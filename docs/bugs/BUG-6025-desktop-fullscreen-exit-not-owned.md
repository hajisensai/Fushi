## BUG-6025 · 视频页退出时把用户自己开的窗口全屏也退掉（Windows / Linux / 网页视频同类）
- **报告**：2026-12-10（PR #5069 审查发现：反馈 XpAJ2EbqvO 的同类实例）
- **真实性**：✅ 真 bug（同一机制，代码路径推断，未设备复现）。反馈 XpAJ2EbqvO 只修了 macOS
  （`third_party/media_kit_video/macos/Classes/plugin/Utils.swift` 的 `enteredFullscreenByUs`），
  「退出时无条件退窗口全屏、不管是不是自己切进去的」在其余出口原样存在：
  - Linux：`third_party/media_kit_video/linux/utils.cc:16` `utils_exit_native_fullscreen` 无条件
    `gtk_window_unfullscreen`。
  - Windows：`fushi/lib/src/pages/implementations/video_fushi/fullscreen.part.dart:547`
    `_exitVideoNativeFullscreen` 无条件 `WindowCaptionChannel.setFullscreen(false)`——用户先按 F11
    （`fushi/lib/src/shortcuts/global_navigation.dart:843` 同一个 runner 全屏）再进视频全屏，退视频
    全屏会把 F11 全屏一并退掉。
  - 网页视频：`fushi/lib/src/pages/implementations/web_video_fushi_page.dart:810` / `:2582`、
    `fushi/lib/src/pages/implementations/video_fushi/web_source.part.dart:2468` 同样无条件
    `setFullscreen(false)`。
  根因是「窗口全屏」没有所有权：每个出口各自 toggle，不知道进入前窗口是不是已经全屏。
- **[x] ① 已修复** — 根因（代码复核确认）：窗口全屏的原生写入散在各视频出口，没有「谁切进去的」记录——
  `fushi/lib/src/pages/implementations/video_fushi/fullscreen.part.dart:547`（Windows 无条件
  `setFullscreen(false)`）、同文件 `:558`（macOS / Linux 无条件 `defaultExitNativeFullscreen`，Linux 插件
  `utils.cc:16` 无条件 `gtk_window_unfullscreen`）、`web_video_fushi_page.dart:817` / `:2593` / `:2601`、
  `video_fushi/web_source.part.dart:2470`。修法：新增 `fushi/lib/src/platform/desktop/window_fullscreen_lease.dart`
  的 `WindowFullscreenLease`——视频类页面窗口全屏的唯一出入口（平台差异：Windows runner 保边框全屏 /
  macOS·Linux media_kit 原生全屏 / 原盘会话 macOS 无边框全屏都收在它的后端里）。进入时先读真值：窗口已全屏
  就记为借用、不写；退出时只有本租约切进去的才切回。租约是窗口级单例，换集接管（BUG-2043）时新集页再次
  `enter` 读到仍全屏、会话还在，就沿用原归属，不需要在页面间传递；租约之外的写入方
  `setDesktopWindowFullscreen`（F11、阅读器 / 漫画全屏、Esc 退全屏、宿主离场归还、进小窗）写之前调
  `supersede()` 让租约放手。进出串行执行，防「进入读真值在途时退出」把归属记反。视频页
  `_enter/_exitVideoNativeFullscreen`、网页档 `web_source.part.dart` dispose、网页视频页 `_toggleFullscreen` /
  dispose 全部改走租约（网页两处 dispose 原先只在 Windows 退出，现三端一致归还租约）；删掉页面里的
  `_macBorderlessFullscreen`（并入租约的 style）。macOS 插件 `enteredFullscreenByUs` 保留（只在租约判定要还原时
  才会被调到，与租约一致，不再是唯一防线）；Linux 插件不必改（只在租约判定要还原时被调）。
  产品规则不变：最后一个全屏宿主离场仍按 `WindowFullscreenHosts` 归还窗口全屏（全屏只属于内容模块）。
- **[x] ② 已加自动化测试** — `fushi/test/platform/window_fullscreen_lease_test.dart`：租约真值表（窗口态进出、
  借用不退、换集接管沿用归属、退出幂等、supersede 后不碰窗口、残留会话自愈、无边框接受 / 被拒回落、进出串行、
  写失败不卡死队列）+ 源码守卫（`lib/` 里窗口全屏原生写入只允许租约与 `setDesktopWindowFullscreen`；后者写前
  先 `supersede()`；视频 / 网页视频出口经租约）。同步改写 `win_fullscreen_flash_guard_test.dart`、
  `video_orientation_fullscreen_guard_test.dart`、`macos_video_trafficlight_hide_guard_test.dart` 钉的旧写法。
- **备注**：同 PR 审查顺带发现 `GlobalLookupController.dismissDesktopLookup`
  （`fushi/lib/src/lookup/global_lookup_controller.dart`）已无调用方，是网页视频窗口宿主档制卡后关卡的
  遗留出口；顶层窗口的「制卡后行为」现由 `_afterMineAcceptedFor` 统一处理，可删。
