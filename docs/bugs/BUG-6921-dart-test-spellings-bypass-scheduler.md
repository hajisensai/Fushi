## BUG-6921 · Dart 测试换个写法就不进调度器
- **报告**：2026-12-30（用户：`packages/` 下的测试直接用 dart 跑，没进调度器；`dart test` 卡住后又直接执行测试文件，内存紧时有一次崩了）
- **真实性**：✅ 真 bug，三处根因：
  1. 登记源 `fushi/tool/test_flow/heavy_commands.dart` 只有 `flutter test` / `dart test` 两种写法，hook（`tool/claude_hooks/require_heavy_lease.mjs` `heavyEntry`）和 `heavy.dart` 的分类都由它派生，所以 `dart run test:test`、`dart x_test.dart`、`xargs` / `bash -c` 里的测试两边都认不出；手敲 `FUSHI_HEAVY=off` 则整条放行。
  2. `dart test` 会卡住，正是改用别的写法的原因：build hooks 里 pdfium_dart 的 `hook/build.dart:52`（`http.Client().get`）与 sqlite3 的下载都没有时限，`fushi/tool/worktree_seed.dart hooks` 能备好它们，却只有 `tool/setup_worktree.ps1` 和本机快照检出调用，且全机器都没有时不会自己下。
  3. 根 `pubspec.yaml` 的 melos `analyze` / `test` / `build:android` 与 `ci/integration-test.sh`、`ci/anki-integration-test.sh` 的 `flutter drive` 裸起重活。
- **[x] ① 已修复** — 写法、包装、shell 与测试文件判据收进 `fushi/tool/test_flow/heavy_dart_test.dart`，JSON、文档表、hook 与 `heavy.dart` 都从它派生；与 `dart test` 同义的先换成 `dart test`，直接执行的按测试记账原样跑；手敲绕过和代理临时脚本里裸起的重活被拒并给出替代；melos 脚本逐包进调度器，`flutter drive` 按构建类排队；`heavy.dart` 排队前备好 hook 要下的库，30 秒没有数据就停并说明原因，能外包的测试改交给别的机器。解析器只写 shell 自己的语法，`timeout` / `env` / `nohup` 等也收进登记源；两个 hook 用同一份枚举（`tool/claude_hooks/shell_inner.mjs` `commandsIn`）。`FUSHI_HEAVY=off node …/heavy_exec.mjs` 同样拒绝；`dart "$W/tool/heavy.dart"` 按文件名判，子代理的等待上限不再丢。
- **[x] ② 已加自动化测试** — `tool/claude_hooks/heavy_spellings.json`（全部写法一张表）由 `tool/claude_hooks/require_heavy_lease.test.mjs` 与 `fushi/test/tools/heavy_commands_test.dart` 各自断言，删任一写法、包装、shell 或它们的选项都红；`fushi/test/tools/heavy_dart_spelling_entry_test.dart` 真跑一遍（含下载失败时只交给别的机器、没有别的机器则不开跑）；`fushi/test/tools/worktree_seed_hook_fetch_test.dart`。
- **备注**：仍认不出的写法逐条列在 `docs/agent/heavy-lease.md`「Dart 测试的各种写法」。用户机器上那次具体卡在哪一步没有日志，没能对上；本机到 GitHub 是通的，没有复现卡住。
