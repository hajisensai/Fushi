## BUG-5656 · 恢复看门狗 8s 仍是 JS 永不回报时的兜底，缺「引擎活着却不回执」的根因信号
- **报告**：2026-12-01（架构重构 G1 ReadingPositionMachine 遗留项，审计域 reader）
- **真实性**：✅ 真遗留。G1 把恢复失败显式建模成位置机的事件（`packages/fushi_engine/lib/epub/reading_position_machine.dart` `RestoreAbandonCause`：JS 回报失败、文档装载失败、引擎注入抛错、引擎丢失、页面销毁；2026-12-01 返修删掉了等待方另起的 10s 墙钟超时 `waitTimedOut`，看门狗成为唯一的时间兜底），这些有明确信号的失败都立刻收尾、不再等 8s。剩下唯一靠时间兜的是「引擎活着、文档装好了、JS 却始终既不回 `onRestoreComplete` 也不回 `onRestoreFailed`」——看门狗（`reading_position_machine.dart:67` `restoreWatchdog`、`:195` `RestoreWatchdogExpired`）8s 后按失败收尾。已知成因是后台 WebView 被 Chromium 节流（rAF 冻结，BUG-2465 / BUG-2529 一族）与 JS 恢复链里未覆盖的异步挂起（图片 Promise 永不 settle 等）。
- **[ ] ① 未修复** — 根本解：JS 恢复链给每个异步阶段（图片等待、分页、恢复滚动）都带超时并以 `notifyRestoreFailed(reason)` 回报，App 可见性变化（后台→前台）作为位置机事件重新武装 / 重试恢复，而不是墙钟兜底。
  - **依赖 G3**：JS→Dart 的失败 / 阶段回执要走 G3 统一 WebView↔Dart 信封（带代际与阶段身份），G3 在 `arch/reader-engine-bridge` 做；信封落地之前 JS 侧的阶段回执没有可靠的身份，只能靠看门狗兜。
  - **删除条件**（集成方 2026-12-01 拍板）：上面两样根因信号（每个异步阶段的失败回执 + 可见性事件重试）都接进位置机、并有覆盖「图片 Promise 挂起」「后台节流」两条路径的测试之后，删除 `ReadingPositionMachine.restoreWatchdog`、`RestoreWatchdogExpired`、`WatchdogArmed` / `WatchdogDisarmed` 与驱动器里的看门狗计时器（`fushi/lib/src/reader/reading_position_driver.dart`）；不在信号做完之前只删不替。
- **[ ] ② 未加自动化测试** — 届时在 reader 引擎 headless 探针（`tool/reader_pitch_headless/`）补「图片 Promise 挂起时 JS 自己回失败」的用例。
- **备注**：看门狗保留为位置机的一个输入事件（截止时刻在位置机里算，抖动不外推，BUG-438），不再是页面里散落的 Timer + 旗。
