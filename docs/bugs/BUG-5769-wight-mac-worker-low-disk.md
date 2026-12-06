## BUG-5769 · wight-mac dist worker 空闲磁盘不足，节点长期不健康
- **报告**：2026-12-02（`dart tool/heavy.dart --status`：`node wight-mac: unhealthy (only 16 GB free disk (needs 20))`）
- **真实性**：✅ 真问题，在机器侧不在仓库代码。调度器的判断是对的：`fushi/tool/sched/sched_remote.dart:77` 按探测报的空闲磁盘与 `min_free_disk_gb`（worker 没报时 `fushi/tool/sched/sched_remote_ssh.dart:125` `kSchedDefaultMinFreeDiskGb` = 20，与 `worker_shim.sh` 默认一致）比较，不足就不派活，避免 checkout / 构建写满磁盘。wight-mac 当前只有约 16 GB 空闲，所以一直不接活，少了一台 macOS 节点。
- **[ ] ① 未修复** — 需机主在 wight-mac 上腾出磁盘（清 `~/fushi-dist` / Xcode DerivedData / Flutter 构建缓存等）到 ≥20 GB 空闲；仓库内无需改动，阈值不应为一台机器下调。
- **[ ] ② 未加自动化测试** — 本条是机器状态，没有可加的仓库测试。
- **备注**：与 BUG-5745（wight-win 的 junction 不受信）同属「朋友机器不可用」，互不相干。
