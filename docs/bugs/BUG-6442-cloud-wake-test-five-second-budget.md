## BUG-6442 · cloud-wake-test-five-second-budget
- **报告**：2026-12-24（本机 Windows 同时跑 7 个测试文件时红一次）
- **真实性**：伪红，机制明确。`fushi/test/tools/sched_cloud_test.dart`「叫机器」组的助手 `want()` 只等 5 秒真实时间（`logged.future.timeout(5 s, onTimeout: () {})`），超时还不出声；整机忙时一次叫机器没走完，`expect(fired, 2)` 就得到 1。单独跑 3 次都绿。
- **[x] ① 已修复** — `want` 仅用于应尝试唤醒的离线节点，直接等成功、拒绝或信箱读失败的日志。冷却期在读信箱前同步返回，单独断言这一步未发生。没有调整生产调度器的延时。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_cloud_test.dart` 在虚拟时钟内阻塞信箱读取，推进一分钟仍未返回，放行后只调用一次触发器并完成。两种提供方都覆盖冷却期。
- **备注**：`fushi/test/tools/` 的调度器代码与 develop 相同，BUG-6402 的改动没碰这段。

- **修复前复核（#5564，`2b7ee37dac36`；之后已由 `2e221101bfc` 修复，下面的行号是修复前的）** 能复现等待不足。用本地替身让 `CloudLink.look()` 等待一个未完成的 Future，`offer()` 立即完成，唤醒回调只递增计数。照 `fushi/test/tools/sched_cloud_test.dart:887–890` 的 `want` 等 5 秒，助手返回时没有日志，计数为 0。放行 `look` 后才收到日志，计数变为 1。应区分预期有回调的调用和因冷却、已有机器等原因提前退出的分支（`sched_remote_cloud.dart:1619–1632`）。
