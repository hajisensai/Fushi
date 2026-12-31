## BUG-6993 · 几个工作区同时备原生库时整机没有并发与内存上限
- **报告**：2026-12-31（用户：本机 4 核 15 GB，两个工作区同时 bootstrap，各「building 7 at the same time」，负载 52、空闲内存接近 0、单库编 10 分钟以上，所有测试跟着堵；`FUSHI_HEAVY_BUDGET_MB=12288` 没挡住）
- **真实性**：✅ 真 bug。修复前 `fushi/tool/sched/sched_policy.dart` 的 `_startsAtOnce` 让本机原生作业在 `_slotBar` 里直接放行，`sched_daemon.dart` 的 `_fitsBudget` 对原生道恒为真，所以它们的内存只挡别人、不挡自己；`tool/native_libs.sh` / `.ps1` 把要编的库全部同时起，每个 cargo / ninja 又按整机核数开并行。另有几条完全不经调度器：在已有租约里备库、手敲的开发态 cargo、带过滤的 `rust_test.sh`
- **[x] ① 已修复** — 整机编译线程由调度器统一发（`fushi/tool/sched/sched_compile.dart`、`sched_jobserver.dart`、`sched_policy.dart` `_compileBar`、`tool/compile_slot.py`），调度器升到 96 代；机制与「不会互相等死」的论证见 `docs/agent/heavy-lease.md`「编译线程」
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_compile_test.dart`：两份检出各备七个库、单独编译用满、被杀归还、持锁者不死锁、内存只放一个、退休中与多调度器、旧客户端持租约等键锁、调度器被杀后换人或轮流、端口被静默程序占用、协调者峰值不入样本、每个类别都有形态
- **备注**：Windows（命名信号量、`native_libs.ps1`）与 macOS 只由代码与 CI 覆盖，没有在真机上实测
