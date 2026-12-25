## BUG-6502 · 小包测试把一台机器的速度量成 25 倍，整套门排队时云端机器一台也不叫
- **报告**：2026-12-25（11:02 共享调度器代数 69，PR #5834 的合并门）。两片各约 798 个 fushi 测试在排队，16 台云端只有 cloud-1 在，其余一直判为不值得叫。
- **真实性**：✅ 真 bug，三处叠加。
  - 各包的测试没有实测用时，`fushi/tool/sched/sched_dist_job.dart` `planSchedTest` 拿文件字节数当毫秒做权重。`packages/fushi_anki` 一批 16 个文件算出约 3 分钟的权重，实际跑 4～7 秒。
  - `sched_daemon.dart` `_onLocalDone` 与远端收尾把每一批都记进同一个机器速度，不分权重是量的还是猜的、整文件还是 `--name` 筛过的。self-mac 因此被量成 0.04，`sched_policy.dart` `_drainMs` 把它当 25 台用。反方向也有：本机没有「太短不算」的门槛，1 个文件的启动开销把本机量成 2.43，可比批次的中位数是 1.16。
  - `sched_policy.dart` `_slotsFrom` 把用不上的槽也数上。两台自有机各 2 个槽，内存只放得下一批 app 测试（self-mac 可用约 11 GB、self-linux 约 16 GB，一批约 9.5 GB），日志里那两片从没在同一台上并排跑过，却各算 2 个。本机空槽也是全数上：同一个工作树在本机一次只能跑一个，两片加起来只用得上 1 个槽，却算了 3 个；调度器之外占着的槽也没扣。本机这部分当天没有影响：两片都让给在线的云端，本机的槽整个没进这笔账；一串不到 20 秒的小作业和批大小下限会受影响。
- **[x] ① 已修复** — 各包的权重改取 app 实测的平均值，与 app 同一个尺度，并标成 `guessed`。机器速度只从可比的批次量，判断只在 `sched_work.dart` `schedSpeedWeightMs` 一处，记完成的批次与看在跑的批次都问它。`_slotsFrom` 只数真的用得上的槽（内存放得下几批、本机同一工作树只算一个），叫不叫云端与批大小下限共用。
- **[x] ② 已加自动化测试** — `sched_policy_test.dart`「what else could do the work (BUG-6502)」三条与「which batches time a node」；`sched_daemon_test.dart`「a package's small batches do not make a machine look fast …」「nor does a batch on this machine」；`suite_timings_test.dart`、`sched_dist_job_test.dart`、`sched_protocol_test.dart` 各一条。
- **备注**：没有真的叫云端机器。按当天的机器、内存与可比批次的速度推算（798 × 2 个测试、cloud-1 已在）：修之前再叫 0 台，只改速度叫 1 台，全部改完叫 7 台；200 × 2 个测试仍是 0 台。
