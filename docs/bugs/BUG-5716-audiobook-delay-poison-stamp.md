## BUG-5716 · 有声书调轴延迟在线同步的推/拉判定裸比较时间戳，毒戳会每轮推送
- **报告**：2026-12-01（架构重构 B7 收时间戳纪律时发现）
- **真实性**：✅ 真 bug。`fushi/lib/src/sync/sync_orchestrator/audiobooks.part.dart:107` 用 `localAt > info.delayUpdatedAtMs` / `:120` 用反向裸比较决定推还是拉，没走 `syncStampNewer`（BUG-3367 / BUG-5612 的未来戳纪律）。本机存了超前的毒戳时每轮都把它推给 host；远端是毒戳时每轮都进拉取分支（落地原语 `applyStampedIntPrefIfNewer` 已拒毒戳，所以不会写坏，但判定与落地不一致、每轮白跑）。
- **[x] ① 已修复** — `fushi/lib/src/sync/sync_orchestrator/audiobooks.part.dart` 推 / 拉判定改用 `syncStampNewer(…, nowMs:)`，推送的戳截到 `capFutureSyncStamp`，与落地原语 `applyStampedIntPrefIfNewer` 同一判据（架构重构 B7 返修，PR #4747）。
- **[ ] ② 未加自动化测试** — 编排器的有声书调轴循环没有现成测试替身；判据与落地原语本身的毒戳用例在 `sync_stamp_discipline_test.dart`。随 BUG-5722 收进寄存器内核时在内核层补两例。
- **备注**：属 H1（有声书同步）域，不在 B7 改动范围。
