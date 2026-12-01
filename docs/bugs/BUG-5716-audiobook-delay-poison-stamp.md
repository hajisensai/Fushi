## BUG-5716 · 有声书调轴延迟在线同步的推/拉判定裸比较时间戳，毒戳会每轮推送
- **报告**：2026-12-01（架构重构 B7 收时间戳纪律时发现）
- **真实性**：✅ 真 bug。`fushi/lib/src/sync/sync_orchestrator/audiobooks.part.dart:107` 用 `localAt > info.delayUpdatedAtMs` / `:120` 用反向裸比较决定推还是拉，没走 `syncStampNewer`（BUG-3367 / BUG-5612 的未来戳纪律）。本机存了超前的毒戳时每轮都把它推给 host；远端是毒戳时每轮都进拉取分支（落地原语 `applyStampedIntPrefIfNewer` 已拒毒戳，所以不会写坏，但判定与落地不一致、每轮白跑）。
- **[ ] ① 未修复** — 根本解：推 / 拉判定改用 `syncStampNewer(…, nowMs:)`，推送前用 `capFutureSyncStamp` 封顶；有声书延迟这类「值 + 戳」偏好对最好收进寄存器内核（register kind），判定只写一处。
- **[ ] ② 未加自动化测试** — 待修时在 `fushi/test/sync/` 加毒戳本机 / 毒戳远端两例。
- **备注**：属 H1（有声书同步）域，不在 B7 改动范围。
