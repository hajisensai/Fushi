## BUG-5746 · 远端批次不回报内存峰值、无上限：analyze 在 16 GB Linux 上被 OOM 杀而非按实测记账
- **报告**：2026-12-02（BUG-5741 后续，用户拍板「按实测记账要做」）
- **真实性**：✅ 真问题。调度日志 tasks.jsonl：远端任务从不带 `peakMb`（只有本机 Job 对象量），远端记账只能用客户端在本机量出的数或按 OS 拍的常数；self-linux 64 次全量 analyze 36 次 exit 247（OOM）。根因：`fushi/tool/dist_test/worker_proc.sh` 不量作业内存、远端没有上限；`sched_remote.dart` `SchedRemoteResult` 无峰值字段；`sched_daemon.dart` 远端任务 `_finishTask` 不记峰值。
- **[x] ① 已修复**：
  - worker：`wp_spawn` 为有 `wp_work_begin` 的脚本起采样器 `wp_mem_watch`，每 2 秒把作业进程组的常驻内存求和（Linux 读 `/proc/*/stat`，macOS `ps -A -o pgid=,rss=`），记峰值；超过 `DIST_MEM_CAP_MB` 就记下并收掉整组；`wp_work_end` 在 stderr 写 `::fushi-dist peak-mb:: N` / `::fushi-dist over-cap:: <cap> <seen>`。
  - 协调端：`sched_remote_ssh.dart` 解析这两行（不算作业输出），trusted 节点的命令带 `DIST_MEM_CAP_MB`（`schedRemoteCapMb`：作业类上限，且不超过节点内存减八分之一）。
  - 调度器：远端峰值写进 tasks.jsonl，启动时读近 14 天；按「节点 × 作业类」用实测 p90（≥5 次，取整 256 MB，`schedMeasuredBookMb`）记账，没有记录退回该作业类上限；超上限的批次如实报为「被 worker 按内存上限收掉」，不算判决，单元改去别处，峰值计入记账。取代上一版按 OS 写死的表。调度代数 14 → 17（16 是同一 PR 里试过的「未测作业类封顶到节点预算」：那等于在别人占着槽、内存未知时也放一条整预算的 analyze 进去，重新打开本 bug 的 OOM，已撤回；17 只为让跑着的 16 退役）。
- **[x] ② 已加自动化测试**：`dist_worker_watch_test.dart`（采样器在 Linux / macOS 上量到峰值、超上限收掉整组；结束时写出两行标记）、`sched_remote_ssh_test.dart`（命令带上限、标记解析）、`sched_daemon_test.dart`（峰值进日志、≥5 次后按 p90 记账、重启后从日志恢复、超上限如实报）、`sched_policy_test.dart`、`sched_stats_test.dart`、`sched_worker_config_test.dart`。
- **备注**：未测过的作业类在节点上独占（记作业类上限，超过节点预算），攒够 5 次实测前遇上别的协调端占着一个槽就不放；2026-12-02 实跑时 self-mac / self-linux 各被一个外部 busy 槽挡住，test 排队约 40 分钟。是否让 worker 按整机可用内存（MemAvailable）把关、从而允许与未知占用并跑，待拍板。
- **备注**：Windows worker（Git Bash）看不到其下 Windows 程序的内存，不回报峰值，按作业类上限记账；shim 节点的命令由已装 shim 决定，不带 `DIST_MEM_CAP_MB`（只回报峰值，不设上限），机主重装 shim 后才有。
