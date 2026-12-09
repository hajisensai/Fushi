## BUG-5993 · dist 内存看门狗杀掉的 flutter test 以 0 退出、超限报告丢失，被当成测试红
- **报告**：2026-12-09（集成 PR #5038 的 local_gate 第 1、4 轮，self-mac 上 246 套件的批次中途中断，127～142 个套件被记成 NEW 红）
- **真实性**：✅ 真 bug（develop 上既有，非 #5038 引入）。
  - 机制：worker 的内存采样器超限时只给工作进程组发 TERM（`fushi/tool/dist_test/worker_proc.sh:445-457` `wp_mem_watch` → `wp_kill`）。flutter_tools 收到 SIGTERM 跑完关闭钩子后以 **0** 退出（`flutter_tools/lib/src/base/signals.dart:144` `exitWithHooks(0, ...)`），关闭钩子杀掉 flutter_tester，正在 load 的套件同一毫秒报 `Bad state: Cannot close sink while adding stream`（`flutter_platform.dart:705-773`），没有 `done` 事件。worker_run.sh 本身没收到信号（否则 trap 以 143 退出，`worker_run.sh:243`）。
  - 超限的唯一旁路是 `wp_work_end` 写到 stderr 的 `over-cap` / `peak-mb` 行；这一行在 self-mac 的长批次里会丢（调度器 `tasks.jsonl` 里该批 `"outcome":"ok","exit":0`、既无 `peakMb` 也无 `peakNone`），`sched_daemon.dart:3155` 的超限改派分支因此不触发，批次被当成退出码 0 的结论收下，dist_test 再因缺 `done` 判红。
  - 两次都是同样 5 个全仓 AST 守卫（`real_async_wait_ratchet_guard`、`process_local_id_guard`、`platform_channel_manifest_guard`、`native_always_no_fallback_guard`、`regex_declaration_body_guard`）在同一批里并发加载：批次清单与顺序几乎相同（246 个里 244 个重合），`--concurrency=5` 下这 5 个同时在跑时组内存越过 `DIST_MEM_CAP_MB=12288`（单个重型守卫批次峰值 7–9 GB）。
  - 合并前同样的现象已出现过：`fushi-local-gate/4180d8a66113` batch 4（12-07）、`93718abc722c` batch 17（12-08）、`fa69ee55247d` batch 7、`20888507cb16` batch 44（self-linux）。
- **[ ] ① 未修复** — 根本修法已上拍板台（`infra-dist-mem-kill-exit-protocol`）：被采样器杀掉的工作在退出状态本身说清楚（超限并进 stdout 退出码标记行 / 专用退出码，调度器从退出行判 infra 改派），不再只靠会丢的 stderr 旁路；同类第二层是批次内存按种类记账、不看批次里有几个重型套件，要给套件计内存权重。跨 worker 脚本与调度器、需下发，按规矩拍板后一次做完。
- **[ ] ② 未加自动化测试** — 随修复一起：worker 侧模拟采样器杀进程组、断言退出行带超限；调度器侧断言该批判 infra 改派、不判测试红。
- **备注**：长批次结尾 stderr 为什么丢（Win32-OpenSSH / sshd / 别的）没查清，属同一修复的一部分（退出状态不再依赖 stderr 后即不影响判定）。
