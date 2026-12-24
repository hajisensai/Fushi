## BUG-6459 · 自动 AI 整理正在跑时又入库的书，要等下次触发才整理
- **报告**：2026-12-24（盘点 BUG-6454 同类写法时发现）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/collections/library_organize_runner.dart:300` 同域在跑时直接返回，去抖定时器只到点一次，漏掉的条目要等下次进库页或扫描。修前行号按 bda9dbd572d。
- **[x] ① 已修复** — 每个域一个 `CoalescedAsyncRunner`，在跑时到点的那次补一轮。补的一轮仍按「上次自动整理开始之后新入库」取条目，没有新条目就不发 AI 请求。
- **[x] ② 已加自动化测试** — `fushi/test/media/collections/library_organize_runner_test.dart`「上一轮还在跑时去抖到点的那一次不丢」。
- **备注**：无。
