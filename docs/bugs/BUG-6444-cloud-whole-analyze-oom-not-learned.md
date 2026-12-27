## BUG-6444 · cloud-whole-analyze-oom-not-learned
- **报告**：2026-12-24（「审查合并PR和拍版」会话：整仓 analyze 在 cloud-8 上跑 793 秒后被系统杀掉，exit 247 oom-kill=1，峰值 13357 MB，预算 14336 MB）
- **真实性**：✅ 真 bug，三处叠加：
  1. `sched_model.dart` `kSchedCloudAnalyzeMb` 把 11462 MB 当成整仓的峰值，其实那次（12:50 cloud-6）只分析 `lib`；只分析 `test` 的一次是 11290 MB。整仓在 wight-mac 上到过 15413 MB，16 GB 的云端机器装不下。
  2. `sched_daemon.dart` `_runRemote`：被节点自己的看守按上限结束的，峰值会记成「至少要这么多」；被系统内存杀手结束的只算一个普通样本，凑满几个才算数，所以同一台机器还会再接。
  3. 峰值按节点名记，cloud-1～8 是同一种一次性机器却各记各的，一台撞了，另外 7 台不知道。
- **[x] ① 已修复** — 整仓 analyze 不再派给云端，也不为它等云端机器；原来只认整仓的「让给云端、不占本机」改成认按目录拆开的各份。被内存杀手结束的也记成下限；云端机器的峰值合在一起算（`schedMeasuredAs`）；起步估算改用于拆开的各份。
- **[x] ② 已加自动化测试** — `sched_daemon_test.dart`「一台云端机器内存不够，其余的也不再接同一份 analyze」，`sched_cloud_test.dart`「按目录拆开的 analyze 让给云端」。
- **备注**：合并门改成按目录拆开做 analyze 是另一条（BUG-6445，分支 `fix/gate-split-analyze`）。
