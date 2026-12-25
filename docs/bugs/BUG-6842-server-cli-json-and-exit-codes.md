## BUG-6842 · 服务端命令行的 JSON 输出、退出码和报错不一致
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5753，7 处）
- **真实性**：✅ 7 处都是真 bug：
  1. `leaderboard status --json` 连不上服务端时先写一份带 `ok: false` 的结果，又经 `io.fail` 再写一份（`leaderboard_commands.dart` `status`）。
  2. `ctl jobs submit`、`jobs … -o`、`logs -f` 直接写文本，不看 `--json`（`ctl_host_commands.dart`、`ctl_commands.dart`）；`jobs result` 的文本产物同样。
  3. `subgen` 的 `VideoSubtitleRecognizeFailure` 分支只写 stderr，漏了另外两个失败分支都有的 `_reportFailedGroup`。
  4. `scan` 的退出码只数扫描错误，补刮那一轮的结果只用来打印（`cli.dart` `_scan`）。
  5. 总入口只接 `NativeLibraryUnavailableError`，命令没自己处理的断网 / 文件错误一路抛成未捕获异常（255，`--json` 没有输出）。
  6. `init --port` 用 `int.tryParse(…) ?? 默认端口`，写错当没写。
  7. 批量替换把 `Timed out` 改成了 `Timed io.out`。
- **[x] ① 已修复** — 1 失败只经 `io.fail` 一份，本机状态并在里面；2 都给 JSON 对象，`logs -f` 一行一个事件，失败文档也只占一行（`CommandIo.streaming` 随 `--follow` 定，读配置、证书等连上之前的失败同样）；3 补上失败记录与原因；4 补刮整个没做成算一项失败，判据与 admin 的补刮任务同一个（`scrapeSweepTaskOutcome`）；5 总入口只接 `IOException` / `TimeoutException` / `http.ClientException`（`cli_environment_error.dart`）：网络与外部程序 69、文件 1，堆栈在 `--verbose` 时给，其余异常原样抛出；`sync pull` 读到半截 JSON 报 76；6 不是 1–65535 的整数报 64、不写文件；7 改回。
- **[x] ② 已加自动化测试** — `packages/fushi_server/test/cli_json_and_exit_codes_test.dart`（真 socket 中途断开、断网跑 `scan`）、`leaderboard_commands_test.dart`、`ctl_commands_test.dart`、`subgen_commands_test.dart`。
- **备注**：单个作品刮削出错不改退出码（与 admin 任务一致），整轮一部都没成才算失败。报错里的地址只留主机名，查询串可能带 key。
