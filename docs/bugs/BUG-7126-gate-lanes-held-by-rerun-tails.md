## BUG-7126 · gate-lanes-held-by-rerun-tails
- **报告**：2027-01-02（应用内反馈 #l4LgxdCHcP：PR #6433 的本机合并门跑了 108 分钟）
- **真实性**：✅ 真 bug。`fushi/tool/local_gate.dart` 同时只跑 2 个单元，一个单元要等最后一次复跑、基线对比都完才算结束。那一轮 12 号单元 4.5 分钟就拿齐了首轮结果，之后一个 39 秒的 suite 在 wight-win 上连着复跑三次，又占了 37 分钟；16 个单元里有 9 个首轮齐了之后还占着位置，合计约 100 分钟，期间约 28 个槽平均只有 11 个在跑。`sched_dist_job.dart` `_advance()` 还让所有红按轮复跑，一台慢机器拖住其余全部。
- **[x] ① 根因修复** — 单元里还没派出去的 suite 不到一成时，`dist_test` 在输出目录留下记号，合并门就开始派下一个单元（`LocalUnitQueue.feeding`），尾巴自己跑完；每个红各自一条复跑链。判红的规则、复跑次数都没变。
- **[x] ② 自动化测试** — `local_gate_claim_test.dart`「a unit with nothing left to hand out holds no other up」；`sched_dist_job_test.dart`「each red is asked about again as soon as its own re-run is back」「says once next to none of its suites waits for a machine」。
- **备注**：用那一轮的真实时刻回算，测试段 108 分钟变成约 52～65 分钟；没有在真实合并门上重跑过。
