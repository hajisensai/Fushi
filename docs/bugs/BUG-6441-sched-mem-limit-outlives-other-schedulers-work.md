## BUG-6441 · 调度器：内存拒收后缩小的批，占内存的若不是本调度器的任务就永远不恢复，作业被切成 1～2 个文件一批
- **报告**：2026-12-24（用户：那台 Linux 能不能加速；对照测试时发现）
- **真实性**：✅ 真 bug。拒收后的单元上限（`_MemShort.units`，BUG-5978）只有一条解除依据：`sched_daemon.dart` `_finishTask` 里「拒收时在跑的**本调度器**任务结束」（`t.startedUs < m.atUs`）。占内存的是别的调度器时，它的结束本调度器看不到，上限留到作业结束，再被拒一次又缩一级，只减不增。现场（2026-12-24，self-linux，235 个套件的 `test/utils`）：21:27:03 守护进程被更新的客户端要求退休，但要把手上的作业跑完；新守护进程同时往这台机器派活。旧守护进程三次被拒（worker 报 `held` 341 / 2456 / 9129 MB，都是新守护进程的批），批从 64 个套件缩到 8 个再缩到 2 个、1 个，共 75 批（70 批跑成），每批约 15 秒，大部分是启动开销，累计占槽 20 分 48 秒；同一组套件没有上限时一批 148 秒跑完。别的机器的调度器、机主自己的程序占内存时同理。
- **[x] ① 已修复** — worker 每次准入成功在 stderr 报 `::fushi-dist mem-room:: <MB>`（`worker_proc.sh` `wp_mem_admit`：可用 − 保留 − 余量，准入那一刻、不含这批自己）；调度器在批次结束时用它给该节点上所有被限的作业重算上限（`sched_daemon.dart` `_roomSeen`），不问内存是谁还的。空间不到被拒那批的需求时，单元数始终少于被拒的数量，不会来回被拒；旧 worker 不报时行为不变。代数 66。
- **[x] ② 已加自动化测试** — `sched_daemon_test.dart`「the most units that fit after a memory refusal follow the room the worker measures at later admissions...」；`dist_worker_watch_test.dart`（真跑 worker 脚本，两次准入各报多少）；`sched_worker_config_test.dart`、`sched_remote_ssh_test.dart`（解析与传递）。
- **备注**：运行中被 OOM 杀掉的批（没有拒收数字）不靠准入空间恢复：开跑前量的空间说明不了它跑起来会用多少。
