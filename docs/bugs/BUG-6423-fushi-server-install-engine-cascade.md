## BUG-6423 · fushi_server 测试在托管 CI 偶发大片「installEngine 已经在这个 isolate 里调用过」连锁失败
- **报告**：2026-12-24（来源：合并任务核对 PR #5608 的 CI，非用户报告）
- **真实性**：现象已证实，根因未查。PR #5608 只改两份查词守卫测试，托管 CI 的 `package-tests (rest)`（run 51376970997 / job 158808832257）却红了：1111 个用例里 32 条错误，日志里 21 次出现「Bad state: installEngine 已经在这个 isolate 里调用过：引擎装配只能装一次」，抛出处是 `packages/fushi_engine/lib/foundation/engine_host_bindings.dart:245`。
- **[ ] ① 未修复** —
- **[ ] ② 未加自动化测试** —
- **备注**：同一份日志里能看到的顺序是：`cli_json_failure_test.dart`、`subgen_commands_test.dart` 都先有一条用例 30 秒超时，同文件后面的用例才开始报 installEngine 重复装配；`server_data_lock_test.dart`、`admin_backups_srs_migration_test.dart` 也各有一条 30 秒超时。待查两件事：为什么会超时（机器慢还是真卡住），以及超时用例的装配为什么没有在下一条用例前复位。
- **复核**（2026-12-27，`3a5b24fa2cc`）：Windows 合跑 `cli_json_failure_test.dart` 与 `subgen_commands_test.dart`，21 项通过，未重现托管 CI 的超时及连锁失败。`packages/fushi_server/lib/src/server_runtime.dart:248–265` 在装配后通过 `finally` 卸载引擎。`test/command_harness.dart:63–65` 的清理重置的是路径。要验证运行重叠的猜想，需对照首条超时命令退出 `finally` 与下一条命令装配的时间，现有记录不能确定先后。
