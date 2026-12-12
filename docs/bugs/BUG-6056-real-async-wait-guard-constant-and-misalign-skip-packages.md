## BUG-6056 · real_async_wait_ratchet_guard 的「恒值判据」与「等待 / 断言错位」两项只扫 fushi/test
- **报告**：2026-12-12（post-merge 汇总，集成 PR #5136 合并后登记）
- **真实性**：✅ 真缺口。同一守卫的预算项已经经 _scannedTestSources()（fushi/test/build/real_async_wait_ratchet_guard_test.dart:571）扫 packages/*/test，但「恒值判据」（:380-390）、runAsync 外 untilReal（:446）、「等待后断言错位」（:521）三项仍写死 Directory('test')。#5137 的 PR 说明里记约 25 处包内测试尚未过这两项。修法：三项都改走 _scannedTestSources()，包内存量逐处按根因修（不进豁免账本），或登记为带清理条件的账本。测试：守卫自身（扫描面声明 + 自检含包内路径）。
- **[ ] ① 未修复** — 根因修法见备注
- **[ ] ② 未加自动化测试** — 见备注
- **备注**：与 BUG-6055 同一守卫，可一并做。
