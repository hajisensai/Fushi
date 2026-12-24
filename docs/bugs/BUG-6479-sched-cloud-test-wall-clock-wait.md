## BUG-6479 · sched_cloud_test 按 5 秒墙钟等叫机器，real_async_wait_ratchet_guard 判红
- **报告**：2026-12-25（修 BUG-6478 时跑 `real_async_wait_ratchet_guard_test.dart` 撞到；与该改动无关，`develop` 811fcb466b7 上就有）
- **真实性**：✅ 既有红。`fushi/test/tools/sched_cloud_test.dart:618`（「叫的那一刻起就算在路上……（BUG-6451）」）用 `while (fired == 0 && DateTime.now().isBefore(end))` 等最多 5 秒，属于守卫 `test/build/real_async_wait_ratchet_guard_test.dart` 禁止的墙钟预算等待：`test/tools/sched_cloud_test.dart：0 → 1 处`。随 BUG-6450 / 6451 的提交 6e27672b540 进来。
- **[ ] ① 未修复** — 改成只看状态的等待（`untilReal`，或等触发回调的完成信号），不往守卫账本里加。
- **[ ] ② 未加自动化测试** — 守卫本身就是判据，修好即绿。
- **备注**：
