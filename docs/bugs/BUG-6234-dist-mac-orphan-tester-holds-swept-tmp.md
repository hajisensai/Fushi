## BUG-6234 · dist-mac-orphan-tester-holds-swept-tmp
- **报告**：2026-12-17（用户：step_processes_test / ocr_kernels_regression_test 只能派给 wight-mac，而它只剩 18 GB，低于 worker 的 20 GB 磁盘门槛，全被拒）
- **真实性**：✅ 真 bug。wight-mac 上 fushitest 名下有 24 个 ppid=1 的 `flutter_tester`（3～12 天前），命令行都指向已被清扫的批次临时目录（`.git/fushi-dist/tmp-<pid>/flutter_tools.*/listener.dart.dill`）；它们攥着被删的文件，`df` 计入、`du` 看不见，结束后可用空间 21 → 40 GB。根因：`fushi/tool/dist_test/worker_proc.sh` 的 `wp_sweep_dead` 只按戳记判定目录主人已死就 `rm -rf`，不管还有谁在用这个目录；而 tester 漏出进程收尾的路径不止一条（例如 `worker_slot.sh` 的 `end_tree` 在 TERM 后 2 秒就 KILL 孤儿脚本，此时脚本 trap 里的 `wp_kill` 还在等 10 秒的宽限、没来得及对进程组补 KILL，组长 flutter tool 已退的 tester 又不在任何进程树里）。Windows 由 #5086 的 job 对象兜住，macOS / Linux 没有对应机制。
- **[x] ① 已修复** — wp_spawn_batch 为每次启动登记进程组和一次性标识。死批次回收仅处理内核确认进程组、继承标识和临时目录同时匹配的成员，逐个发送信号，不按命令行匹配、不递归处理子树。无法验证时保留进程、告警。Windows 仍走 Job。
- **[x] ② 已加自动化测试** — dist_worker_watch_test.dart 在模拟进程表中验证登记、孤儿、复用组号、观察日志的进程及子进程、旧批次无登记的边界。测试不向机器上的进程发送信号。
