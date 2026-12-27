## BUG-6402 · dist-worker-unused-caches-chrome-clones
- **报告**：2026-12-24（用户：self-mac 只用来编译，却只剩 19 GB，自动清理呢？）
- **真实性**：✅ 真 bug，两个根因。① 清理只在派到活之后的准备步骤里跑（`fushi/tool/dist_test/worker_prepare.sh` 调 `worker_cache.sh flutter-caches`），且只限份数、不看多久没用；磁盘低于 20 GB 的节点不派活（`fushi/tool/sched/sched_remote.dart` 的 `minFreeDiskGb`），清理也就再也不跑，自己缓不过来。② macOS 上 Chrome 从自己的一份副本运行，正常退出才删；测试与探测超时都是直接杀掉它，每次留一份（在 self-mac 上实测：运行中强杀留 1 份，正常退出留 0 份）。self-mac 攒了 1654 份，删掉后剩余空间由 91.6 GB 到 122 GB。
- **[x] ① 已修复** — `worker_cache.sh` 新增 `sweep`：清 2 天没用过的缓存与 Chrome 副本，每类留最近用的一份，正在干活的检出跳过；由能力探测（`worker_slot.sh exes`）在后台启动，不依赖派活。所有直接启动无头 Chrome 的地方带 `--disable-features=MacAppCodeSignClone`，不再产生副本（同机实测强杀后留 0 份）。
- **[x] ② 已加自动化测试** — `dist_cache_test.dart`（sweep 清什么、留什么、跳过在用的检出）、`dist_slot_test.dart`（探测启动清理且不等它）、`dist_host_exe_guard_test.dart`（每处启动都带该开关）。
- **备注**：self-mac 上 `dev/hibiki` 里 7～10 月旧工作树的编译产物是手工清的，不在自动清理范围。
