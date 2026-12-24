## BUG-6442 · 每天自动备份时「每周 / 每月」保留档不生效，最老只有 7 天前
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5724）
- **真实性**：✅ 真 bug。`planBackupRetention`（`packages/fushi_core/lib/src/utils/backup_retention.dart`）按备份的年龄分桶，桶内留最新一份。每过一天都有一份刚满 7 天的进入第二个桶，把桶里原来那份顶掉，更老的永远攒不出来。本机还原点、文件夹 / 云端 / 服务器副本、无头服务端自动备份共用这个函数，全部受影响；Lapis 模板备份不分层（只有最少 10 份 + 90 天），不受影响。
- **[x] ① 已修复** — 桶号改用备份自身时刻的 UTC 天号（周 = 7 天、月 = 30 天），备份落在哪个桶从此不变；窗口条件仍按年龄。每天备份时稳定留下 7 天每天、4 周每周、3 个月每月各一份。
- **[x] ② 已加自动化测试** — `packages/fushi_core/test/backup_retention_test.dart` 逐日「写一份、修剪一次」跑一年；`packages/fushi_server/test/server_auto_backup_test.dart` 对服务端同样跑半年。
- **备注**：已被删掉的旧备份找不回来，升级后周档、月档从现有的备份开始重新攒。总大小上限仍从最旧的删起，单份很大时周档、月档会先让位。
