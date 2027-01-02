## BUG-7123 · dist-batch-overhead-never-measured-on-linux
- **报告**：2027-01-02（应用内反馈 #WMzh9eX0uS 第 1 条：云端热机每批准备 20～26 秒、wight-win 251 秒）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_stats.dart:280`（修前）`schedBatchOverheadMs` 只认批次最后一行 JSON 是 `done`；Linux 节点的最后一行是 `suite_reads.sh` 追加的 `fushiReads`（`fushi/tool/test_flow/suite_reads.sh:73`），于是固定开销永远量不到：`tasks.jsonl` 里云端与 self-linux 几千批只有 0～2 批带 `overheadMs`，self-mac 是 100%。后果：批次下限退回 20 秒（`sched_policy.dart` `schedBatchFloor`），实测每批固定开销 28～50 秒的云端机器被切成一两分钟的小批，一半时间在路上；节点速度也把这段算成了机器慢。一批分几次起测试进程时还只算最后一次。
- **[x] ① 根因修复** — `SchedRunnerClock` 收每一行，累加测试进程自己报的每次 `done` 与首个用例的时刻，后面跟什么行都不影响；断在中途的不记。`sched_daemon.dart` 改用它。
- **[x] ② 自动化测试** — `fushi/test/tools/sched_stats_test.dart`「a batch's own time is its runner's」；`sched_daemon_test.dart`（BUG-6447 那条）的假节点末尾带上 `fushiReads` 行，修前红。
- **备注**：云端机器信箱一来一回本身（codex p50 约 50 秒、Claude 约 28 秒）没有变短，变的是每批装得更多、来回次数变少。
