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
- **[ ] ① 未修复** — 根本方案：窗口全屏收成单一所有者（Dart 侧一个 lease：进入时读
  `WindowCaptionChannel` / 平台的「当前是否全屏」，只有本次真的切进去才在释放时切回；换集接管
  BUG-2043 时把 lease 交给新页而不是重新 enter），所有视频 / 网页视频出口都经它；macOS 插件里的
  `enteredFullscreenByUs` 届时并入。跨模块、改用户可见行为，按 CLAUDE.md 走拍板台定批次。
- **[ ] ② 未加自动化测试** — lease 的进入 / 释放 / 接管真值表单测 + 「视频 / 网页视频页不直接调
  setFullscreen(false) / defaultExitNativeFullscreen」源码守卫。
- **备注**：同 PR 审查顺带发现 `GlobalLookupController.dismissDesktopLookup`
  （`fushi/lib/src/lookup/global_lookup_controller.dart`）已无调用方，是网页视频窗口宿主档制卡后关卡的
  遗留出口；顶层窗口的「制卡后行为」现由 `_afterMineAcceptedFor` 统一处理，可删。
