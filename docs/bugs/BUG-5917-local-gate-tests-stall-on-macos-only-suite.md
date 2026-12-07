## BUG-5917 · local_gate 的 tests 项卡在只能 macOS 跑的 onnx 守卫（self-mac 内存不够、wight-mac 不可达）
- **报告**：2026-12-07（对 PR #5003 连跑三次 `dart tool/local_gate.dart --pr=5003`，三次都卡在同一处）
- **真实性**：✅ 真问题（基础设施），不是代码红。`local-gate/tests` 每次都是 597/598 个 suite 通过，剩下的 `fushi/test/onnx/onnx_desktop_ffi_backend_guard_test.dart` 被 dist 计划判成「needs macos」：用例里出现了 `Platform.isMacOS`（第 102 行的桌面判定），计划器据此要求它必须在 mac 上跑。可用的 mac 节点只有两台：
  - `self-mac`：可用内存一直在 6.7–6.9 GB 之间，比调度器要求的 7680 MB 少，且另留 2048 MB。机器上占内存的是用户自己在用的程序：Chrome、ChatGPT、VS Code，以及开着约 20 小时的 iOS 模拟器。
  - `wight-mac`：ssh 超时，不可达。

  调度器等满 600 s 后报 `DIST TEST VERDICT: NOT RUN`（exit 75），local_gate 把 tests 项判红，`gate` 写不出来。这个守卫属于目录枚举型（`[scope]`），每条 PR 都会选中，所以 mac 一紧张，所有 PR 的本机门都过不了。托管那一侧又被 BUG-5916 的既有红挡住，两条路同时堵死。
- **[x] ① 已修复** — 根因在计划器：`dist_plan.dart` `scanSuiteRequirement` 见到 `Platform.isMacOS` 就钉 macOS，不管它是不是 `Platform.isWindows || Platform.isLinux || Platform.isMacOS` 这种在每个 worker 平台上取值都相同的判断（onnx 守卫第 103 行的 `usesFfiOnnxBackend` 就是）。新增 `_platformInvariantChecks`：`||` 并列（或 `!` + `&&` 并列）覆盖 windows / macos / linux 全部三种 worker 平台的判断不参与钉平台；两端紧挨 `&&` / `!` 的（优先级会改语义）照旧钉。真正只能在 mac 跑的 suite 仍钉 mac：mac 节点暂时不可用时调度器排满 10 分钟退 75（`NOT RUN`，local_gate 判红），整个集群配置里没有 mac 节点时 `DistNoWorker.leftToCi` 只放行 Linux，mac / windows suite 判 not run——都不会把「0 执行」算绿，也不会无限排队。修后全量计划 `dist_test.dart --dry-run test` 仍有 28 个 macos suite（都是真按 mac 分支的），onnx 守卫不在其中（分支 `fix/bug5915-card-media-schema`，a0c7521b84）。
- **[x] ② 已加自动化测试** — `fushi/test/tools/dist_plan_test.dart`「a check with the same value on every worker platform pins nowhere」：三端并列 / 带移动端名的并列 / `!`+`&&` 并列不钉；只并列两端的钉缺的那端；与 `&&` / `!` 混写的照旧钉；并列之外另有单独 `if (Platform.isMacOS)` 的仍钉 mac。
- **备注**：三次实跑的日志在 `%TEMP%/fushi-local-gate/0bcb75b74bf2/tests.log`、`fcb60ab121d9/tests.log`。
