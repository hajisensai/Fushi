## BUG-5646 · CLI --json 结果渲染格式未收成一份
- **报告**：2026-11-30（用户：架构重构 PR #4679 返修八轮盘点时发现）
- **真实性**：✅ 真问题（输出约定漂移，不是崩溃）。PR #4679 已把 `--json` 的登记 / 读取与输出通道收成 `packages/fushi_server/lib/src/commands/command_io.dart` 一份（`CommandIo` / `addJsonFlag` / `wantsJson`，守卫 `test/cli_output_convention_guard_test.dart`），但**结果的渲染**还有两种格式各写各的：
  - 走 `CommandIo.writeJson` 的命令（subs / video / leaderboard / import / ocr / audiobook / subgen）一律缩进两格；
  - 没接 `CommandIo` 的命令模块直接往 `CliModule` 给的 sink 写，有的紧凑 `jsonEncode`：`backup_commands.dart:154`/`:251`、`dict_commands.dart:419`/`:462`/`:506`（还直接写 `stdout`）、`export_commands.dart:217`、`media_server_commands.dart:306`、`sync_commands.dart:899`、`tracking_commands.dart:194`；有的内联 `JsonEncoder.withIndent('  ')`：`discover_commands.dart:237`、`stats_commands.dart:439`、`media_server_commands.dart:443`/`:624`/`:648`、`sync_commands.dart:653`/`:781`、`tracking_commands.dart:156`、`ctl_commands.dart:1298`（`_pretty`）、`ctl_download_commands.dart:428`（`_pretty`）、`ctl_host_commands.dart:656`/`:889`、`ctl_srs_commands.dart:546`。失败时也只有 `CommandIo.fail` 会在 stdout 给 `{"ok":false,...}`，这些模块没有。
- **根本方案**：全部 CLI 命令模块的输出端改成 `CommandIo`（`CliModule.run` 把 `o` / `e` 换成一个 `CommandIo`，`json` 由 `commandChainWantsJson` 决定），结果一律 `writeJson`、失败一律 `fail`；删掉各处 `_pretty` / 内联 encoder；守卫加一条「`lib/src/commands` 与 `lib/src/ctl` 下 stdout 结果不许绕过 `CommandIo.writeJson`」。紧凑改缩进会改变逐行解析 stdout 的脚本看到的形态，需要同时核对测试里按行取 JSON 的断言。
- **[ ] ① 未修复** —
- **[ ] ② 未加自动化测试** —
- **备注**：登记文件与 `--json` 的 help 文案已在 PR #4679 统一（一份 `addJsonFlag`）；本条只剩渲染格式与失败出口。凭据 / 缓存文件（`media_server_commands.dart:115`、`sync_commands.dart:147`、`subgen_commands.dart:738`）写盘用的 encoder 不是 CLI 输出，不在本条范围。
