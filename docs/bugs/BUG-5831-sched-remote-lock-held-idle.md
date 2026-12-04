## BUG-5831 · 跨机器：批与批之间远端槽锁仍被本机守护进程持着，别的机器只能 busy
- **报告**：2026-12-04（#4869 复审 F6，协调方登记；该 PR 只解决同一台机器上各守护进程之间的互撞）
- **真实性**：✅ 真问题（设计缺口，尚未实测别的机器撞到的次数）。远端槽锁按 tenure 跨批次、跨作业长期持有，空闲 10 分钟才放（`fushi/tool/sched/sched_remote.dart:28` `kSchedRemoteIdleRelease`；`fushi/tool/sched/sched_daemon.dart` 空闲释放），worker 侧要 15 分钟没有心跳才判陈旧（`fushi/tool/dist_test/worker_slot.sh:61` `LOCK_STALE_MIN=15`）。批与批之间槽上并没有进程在跑，但锁仍写着本机的 tenure：**另一台机器**（另一个协调端）的调度器在这段时间拿这个槽只能拿到 `busy`，退避后再试，最长要等约 10 分钟。#4869 用 `remote-slots/` 记录让同一台机器上的守护进程共用 tenure，跨机器的情况没有解决。
- **[ ] ① 未修复** — 根本方案（二选一，或组合，待定）：
  - (a) 锁区分「有活的持有者」与「批与批之间」：worker 侧锁记录「当前步骤 / 最近一次步骤结束时间」，批与批之间没有存活持有进程的锁允许另一个协调端接管（不等 15 分钟陈旧），原持有者下次拿槽时发现被接管就按 `lost()` 走回收、按冷处理；
  - (b) 每批拿锁、批完即放，warm / have 状态留在远端（按提交记在 checkout 里，由 worker 报告），换持有者不必冷启动，长期持有就不再必要。
  - 两种都要改 `worker_slot.sh` 与 shim 的锁协议（scripts_version 随之变）、`sched_remote_ssh.dart` 的持锁 / 续租逻辑，属跨端协议改动，#4869 合并后另开 PR。
- **[ ] ② 未加自动化测试** — 修复时在 `fushi/test/tools/dist_slot_test.dart` 补「批与批之间另一协调端能拿到槽」，在 `fushi/test/tools/sched_remote_ssh_test.dart` 补「被接管后原持有者按回收走」。
- **备注**：不用延长 / 缩短超时顶着：任何固定的空闲时长都只是在利用率与冷启动之间挪动问题。
