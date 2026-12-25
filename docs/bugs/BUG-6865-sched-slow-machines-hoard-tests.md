## BUG-6865 · sched-slow-machines-hoard-tests
- **报告**：2026-12-25（用户：Claude 机器不够时补 Codex 机器，反而拖慢整轮。17:31:23 开始的 fushi 全量，其余机器 17:54:08 前全干完，8 台 codex 手里的 572 个文件到 18:06:15 才跑完）
- **真实性**：✅ 真 bug。① `fushi/tool/sched/sched_policy.dart` `schedPlace` 按准备好的机器切批，还没准备好的机器在开始准备时就领走一整批（`fushi/tool/sched/sched_daemon.dart` `_start`），准备期间谁也拿不走；测试又从不出副本。② 没量过准备时间的云端机器派活时按 20 秒估（`schedPrepareMs`），实际 12～18 分钟。③ 准备没有上限，历史记录里有卡 20～70 分钟的
- **[x] ① 已修复** — 准备期间手里的文件只是预订：预计准备超过 60 秒的只订 1 个；别的机器闲了直接拿走（`_Round.placeReclaimed`），被拿光的停止准备；准备好那一刻才按剩下的活切批（`schedUnitsWhenReady`）；准备有上限（`schedPrepareLimit`），超了退回文件并让这个槽歇着；没量过的云端机器按 15 分钟估。对所有远端节点一样，不认名字
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_slow_prepare_test.dart`（规则，以及用当天真实批次、到场和准备时间的整轮回放）、`sched_daemon_test.dart`「a machine long at getting ready keeps nobody waiting」「a slot that never gets ready is stopped and rests」
- **备注**：缩短 codex 首次准备本身、按实测到场时间判断要不要叫，是后续两批
