## BUG-6427 · 调度器忙时改 workers / cloud 配置迟迟不生效
- **报告**：2026-12-24（用户：接入云端节点时，`cloud.local.json` 存盘后 `sched status` 里约 2 分钟没有 `cloud-1`，文档写的是几秒内生效）
- **真实性**：✅ 真 bug。`fushi/tool/sched/sched_daemon.dart` 的 `_maybeReload`（修前 4000 行）要等到没有任何远程任务在跑才整批重建远程节点，等待期间又照常往远程派新活，队列满时可以一直等不到。同一处的 `_configStamp` 到重建时才更新，所以等待期间每 2 秒重复一行 `workers config changed`（实测 11:21:01 起刷屏，11:22:59 才生效）。
- **[x] ① 已修复** — 配置读出来是一份条目清单（`SchedRemoteEntry`：名字、配置原文、怎么造），`_settleRemotes` 按节点对账：条目没变的保留原对象（锁、热检出、在跑的批次都不动）；变了或删了的不再接新活，本调度器在它上面的批次做完就关闭，再造新的。新增节点立刻可用。代数 58 → 59。
- **[x] ② 已加自动化测试** — `fushi/test/tools/sched_daemon_test.dart`「a changed config takes effect node by node」三条；`sched_cloud_test.dart`、`sched_remote_ssh_test.dart` 核对哪些改动算「条目变了」。
- **备注**：正在跑的旧调度器要等代数 59 合入 `develop` 后被新版接替才有这个行为。
