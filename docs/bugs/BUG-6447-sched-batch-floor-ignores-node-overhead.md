## BUG-6447 · 批次下限不看节点的固定开销，云端片尾一批只有几个文件
- **报告**：2026-12-24（用户：合并门的测试要跑几个小时，要根本修）
- **真实性**：✅ 真 bug。`fushi/tool/test_flow/dist_plan.dart` `distChunkBudgetMs` 的下限对所有节点都是 20 秒。云端每批的信箱往返加进程起停实测中位数 26.6 秒（214 批；wight-mac 12.4，self-linux 2.8，self-mac 3.2），片尾的小批大半时间花在路上。云端 704 个 9 文件以下的小批，此前在该节点都没有内存拒收，与缩批（BUG-6441-sched-mem-limit-outlives-other-schedulers-work）无关。
- **[x] ① 已修复** — 调度器按节点实测开销（每批墙钟减去测试进程自己报的时长，最近 9 批取中位数，云端机器合用，写进 `tasks.jsonl`、重启后读回）定下限：开销最多占一批的 1/4，封顶 2 分钟；同时不超过「所有待跑的活全部跑完」所需的时间，最后一大批不会拖在慢机器上。内存定的个数仍然优先。
- **[x] ② 已加自动化测试** — `sched_policy_test.dart`「batches of a node with an overhead」；`sched_daemon_test.dart`「what a node's batches take besides their tests is measured」
- **备注**：下限只在 `sched_policy.dart` `schedBatchFloor` 算一处。替 GitHub 跑分片的批次仍封顶 1 分钟。
