## BUG-6884 · 墨水屏或减弱动态效果下，控制条与阅读器换章遮罩在构建途中标脏
- **报告**：2026-12-30（选集面板真 app 复测时发现：播放中切到墨水屏报「setState() or markNeedsBuild() called during build」；用户：老问题修掉）
- **真实性**：✅ 真 bug，只在调试版断言，正式版没有可见症状。淡出时长被压成 0 时，隐式动画在 `didUpdateWidget` 里同步触发 `onEnd`，这时对上层 `setState` 不合法。`third_party/media_kit_video/lib/media_kit_video_controls/src/controls/material_desktop.dart:1117` 与 `material.dart:1349` 在 `onEnd` 里卸下控制条；`fushi/lib/src/pages/implementations/reader_fushi_page.dart:4423`、`:4447` 在 `onEnd` 里收掉换章遮罩，是同一写法。
- **[x] ① 已修复** — 时长为 0 时不等 `onEnd`：控制条两端共用 `VideoControlsMountState`，隐藏的同一次 `setState` 就卸下；阅读器在内容就绪那次重建里收掉遮罩。悬浮球在不做过渡时不再留吸附标记。
- **[x] ② 已加自动化测试** — `media_kit_video_zero_duration_fade_test.dart`、`reader_page_turn_controller_test.dart`；`implicit_animation_on_end_guard_test.dart` 要求每个隐式动画的 `onEnd` 都说明零时长由谁收尾。
- **备注**：同一轮发现的 `AnimatedSize` 布局断言见 BUG-6406。
