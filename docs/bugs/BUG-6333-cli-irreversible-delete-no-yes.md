## BUG-6333 · 命令行里部分不可恢复的删除不要求 --yes
- **报告**：2026-12-20（外部 PR #5421，#5376 审查第 6249 项；2026-12-22 拍板「做」：一律要求，规则收进单一来源）
- **真实性**：✅ 真 bug。`--yes` 由每条命令各自手写判断（如 `ctl_admin_commands.dart` 的 `_confirmedById`、`data_commands.dart` 的 `_requireYes`），漏写就直接发出删除：服务端 `contents rm` / `backup rm` / `profiles rm` / `libraries rm --purge` / `pairing revoke` / `device-backups rm <键> <id>` / `videos rm` / `anki logout --discard-unsynced` / `raw|host DELETE`、离线 `dict rm` / `sync forget`；桌面端 `bookmark rm` / `favorite rm` / `audiobook job-rm` / `peer pair-link --revoke` / `game source-remove` / `game events-clear`；`op call` 也不查。服务端 9 条 DELETE 端点还没标风险级（缺省只读）。
- **[x] ① 已修复** — `OpSpec.irreversibleDelete` 由风险级派生，`CtlCommandSpec.request` 与 `/ops/call` 各一处强制；还在自己拼请求的命令按 HTTP DELETE 判，例外用 `CtlDeletion` 写明；端点补齐风险级，删除形状的操作标成只读时登记即报错。
- **[x] ② 已加自动化测试** — `packages/fushi_cli/test/delete_confirmation_guard_test.dart`、`packages/fushi_server/test/ctl_delete_confirmation_guard_test.dart`、`fushi/test/ops/ctl_delete_confirmation_guard_test.dart` 探遍整张命令表：新的破坏性命令没要求 `--yes` 就红。
- **备注**：能撤销的删除（移出合集、摘标签、清封面、单个网页书签、不带 `--purge` 移除库根）不要求。
