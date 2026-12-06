## BUG-5797 · 远端 worker 的内存峰值在 macOS 上缺报 / 严重少报，短作业报出几 MB 的假峰值
- **报告**：2026-12-02（调度器 PR #4794：self-mac 上跑的拆分 analyze 各份都没回报峰值，共用日志里 self-mac 的 analyze 记录大多没有 `peakMb`；集成方要求查清 macOS 上为什么拿不到并修到每次都回报）
- **真实性**：✅ 真 bug，三个根因（逐个在 self-mac / self-linux 上实测过）：
  1. **macOS 用 `ps rss` 量错了东西**：`fushi/tool/dist_test/worker_proc.sh` 修复前的 `wp_group_rss_mb`（Darwin 分支 `ps -A -o pgid=,rss=`）只量常驻未压缩页。macOS 把忙机器的内存大量压缩：当时 self-mac 压缩器里存着约 14.5 GB（`vm_stat` 951396 页 × 16 KB），10 个孤儿 `flutter_tester` 在 `ps` 里各 0.6 MB，`top` 的 MEM（物理占用，含压缩 / 换出）是 590–926 MB；同一进程组实测 footprint 926 MB 对 rss 0 MB、1236 MB 对 6 MB。量出来偏小就把下次记账压得过低。
  2. **第一眼被当成峰值，短作业要么没峰值、要么假峰值**：采样器 `wp_mem_watch` 在作业刚 fork 时取第一眼（几 MB）就写进峰值，之后每 2 秒才再看。作业不到 2 秒就结束时只剩那一眼：共用日志里 self-mac 有「6 秒的 dart test 峰值 6 MB」这类记录，被当作实测样本计入 p95；作业在第一眼前就没了则什么都不报。
  3. **快照里没有采样器的作业不会有峰值**：worker 脚本取自被测提交的快照（`sched_remote_ssh.dart` 的远端命令是 `bash fushi/tool/dist_test/worker_*.sh`）。等价核对用的参照提交 30c5e924ba 的 `worker_proc.sh` 还没有采样器，所以那次 self-mac 上的各份一条峰值都没有——不是 mac 采不到。采样器之后的快照在 mac 上实测能报。
  - 另：协调端原来不区分「没采到」和「采到 0」，0 会当样本（只是旧采样器恰好不写 0）。
- **[x] ① 已修复**（PR #4794）：
  - macOS 改量物理占用：`wp_group_mem_mb` Darwin 分支读 `top -l 1 -stats pgrp,mem`（约 0.3 秒一次），按组求和与单位换算在 `wp_top_group_mb`；Linux 仍读 `/proc/*/stat` 的 rss。
  - 采样器不再保留第一眼，前两秒每 0.2 秒看一次，之后每 `DIST_MEM_EVERY` 秒（2）；读不到内存（Git Bash）就记下原因。
  - 结束时的报告行改经 `wp_report` 写（子 shell 里忽略 SIGPIPE）：会话已断时只是写失败，脚本照常以自己的退出码结束——每个作业现在都会写一行，否则 HUP 的收尾会变成 141。
  - `wp_work_end` 没有峰值时改写 `::fushi-dist peak-none:: <原因>`（`kDistPeakNoneMarker`），不再静默。协调端把它解析成「没采到」：不计样本，写进 tasks.jsonl 的 `peakNone`（与 `peakMb` 二选一），`peak-mb:: 0` 和日志里 ≤0 的 `peakMb` 都不算样本（`distWorkerMemoryLine`、`SchedTaskRecord.fromJson`）。
- **[x] ② 已加自动化测试**：
  - `fushi/test/tools/dist_worker_watch_test.dart`：`wp_top_group_mb` 按 top 的 MEM 求和（K / M / G、+/- 后缀、只算本组），且 Darwin 分支用 top 不用 rss；没有峰值时写 `peak-none`、不写 `peak-mb`；Linux / macOS 上一秒的 300 MB 作业在 `DIST_MEM_EVERY=30` 下仍报出 >250 MB，0.05 秒的作业报 `peak-none`；Git Bash 上报「读不到」。本机（Windows）与 self-mac、self-linux 上都跑过；把采样器改回旧行为（保留第一眼、不密采、mac 用 rss）时这两条在 self-linux 上变红。
  - `fushi/test/tools/sched_worker_config_test.dart`：`peak-none` 行和 `peak-mb:: 0` 都解析为无峰值；脚本里的标记与常量一致。
  - `fushi/test/tools/sched_stats_test.dart`：日志里的 `peakNone` / `peakMb: 0` 不算样本。
  - `fushi/test/tools/sched_daemon_test.dart`：6 个只带 `peakNone` 的远端批次不产生记账、日志写 `peakNone` 不写 `peakMb`，重启后读日志也不计。
- **备注**：
  - 第 3 条是「worker 脚本随快照走」的设计边界：采样器之前的旧快照仍然不会报峰值，现在日志里表现为既无 `peakMb` 也无 `peakNone`，记账端照样不计。要让旧快照也报，得让调度器自带 worker 脚本、不取快照里的，波及所有 worker 脚本和 shim 节点，没在本 PR 做。
  - 顺带看到：self-mac 上有约 10 个父进程为 1 的孤儿 `flutter_tester`（各占 0.6–1.2 GB 物理内存），是别的运行留下的，本 PR 未处理。
