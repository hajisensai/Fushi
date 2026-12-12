## BUG-6004 · dist prepare 发了 nonce 却没收到退出行时，ssh 的 0 仍被当成「准备成功」
- **报告**：2026-12-09（PR #5048 审查发现；与 BUG-5993 同一类：「发了 nonce、没有退出行时把 ssh 的退出码当判决」）
- **真实性**：✅ 真缺口（代码路径已验证，未在节点上复现过实际丢行）。#5048 给批次加了 `DistRemoteNoExitLine`（`fushi/tool/sched/sched_worker_config.dart` `distRemoteEnd`：`exitLineSent && (sshExit == 0 || !printedNothing)` → 按 infra 改派），但 prepare 没进这条规则：
  - `fushi/tool/sched/sched_remote_ssh.dart:1409` `final int exit = said.marked ?? r.exitCode; if (exit == 0) return;`——prepare 发了 nonce（`worker_prepare.sh:75` 把它交给 `worker_watch.sh` 的 `finish` 写退出行），退出行丢了而 ssh 退 0 时直接当准备成功，后续批次落在一个状态未知的 checkout 上。
  - `fushi/tool/sched/sched_remote_ssh.dart` `_remoteEnd` 对 prepare 固定传 `exitLineSent: false`，所以走到 `_stepCode` 时也不会判成 `DistRemoteNoExitLine`。
- **根因**：「发了 nonce 的步骤，没有退出行就不是判决」这条规则只在批次的 `_judge` 一处成立，prepare 的判定（`:1409` 的提前返回 + `_remoteEnd(exitLineSent: false)`）仍是旧语义；规则没收进所有带 nonce 步骤共用的一处。
- **[ ] ① 未修复** — 方向：prepare 也按 `exitLineSent: exitLine != null` 走 `distRemoteEnd`，去掉 `said.marked ?? r.exitCode` 的提前成功判定，让「带 nonce 的步骤」只有一个判定入口；没有退出行时按 `DistRemoteNoExitLine` 处理（slot `lost()` + `_unsettle`，与链路断开同路）。
- **[ ] ② 未加自动化测试** — 在 `sched_remote_ssh_test.dart` 补一条：prepare 发了 nonce、stdout 无退出行、ssh 退 0 → 抛 `SchedRemoteFailure`，不当成准备成功。
- **备注**：非阻塞 #5048：prepare 不受内存采样器收掉（`worker_watch.sh` 不采样），BUG-5993 的「TERM 后以 0 退出」场景不经过这里；实际丢行概率低。
