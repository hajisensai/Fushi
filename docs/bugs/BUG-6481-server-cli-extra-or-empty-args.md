## BUG-6481 · 服务端命令行多给或给空的参数被忽略：删多了、漏删了还报成功
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5743）
- **真实性**：✅ 真 bug。位置参数由每条命令各自按下标取，没人核对个数：`pairing revoke 手机 平板`、`downloads rm 12 13 14` 只处理第一个；`optionalPositional` 把空串当「没给」，`device-backups rm "$DEV" "$ID"` 里 `$ID` 为空就删掉整台设备的备份。离线的 `pair revoke`、`leaderboard logout` 没有 `--yes`（BUG-6333 漏了，离线守卫的动词表里没有这两个词）。
- **[x] ① 已修复** —
  - 在线命令：`CtlCommandContext` 记下命令读到第几个位置参数，`CtlCommandSpec.request` 与 `runCtlCommand` 在发请求 / 连接之前统一拒绝没读到的（`rejectUnread`）；不可恢复的删除里任何参数是空白也拒绝。桌面端 `fushi_cli` 用的是同一份，一起生效。
  - 离线命令：分发前按 `commands/cli_positionals.dart` 的约定表核个数，没登记的命令一个都不收；删除 / 吊销类（`dict rm`、`sync forget`、`pair revoke`、`leaderboard logout`）统一要 `--yes`、不收空参数。
  - `ctl device-backups rm` 删整台要写 `--all`。
- **[x] ② 已加自动化测试** — `packages/fushi_server/test/cli_positionals_test.dart` 探遍整张 ctl 命令表与离线参数表，另有真库的吊销 / 退出登录用例；`ctl_commands_test.dart`、`ctl_device_backup_commands_test.dart`；`ctl_delete_confirmation_guard_test.dart` 的离线动词加上 `revoke`、`leaderboard logout`。
- **备注**：没做「一次处理多个 id」，多给就报错。
