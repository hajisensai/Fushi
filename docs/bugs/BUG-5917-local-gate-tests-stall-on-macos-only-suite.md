## BUG-5917 · local_gate 的 tests 项卡在只能 macOS 跑的 onnx 守卫（self-mac 内存不够、wight-mac 不可达）
- **报告**：2026-12-07（对 PR #5003 连跑三次 `dart tool/local_gate.dart --pr=5003`，三次都卡在同一处）
- **真实性**：✅ 真问题（基础设施），不是代码红。`local-gate/tests` 每次都是 597/598 个 suite 通过，剩下的 `fushi/test/onnx/onnx_desktop_ffi_backend_guard_test.dart` 被 dist 计划判成「needs macos」：用例里出现了 `Platform.isMacOS`（第 102 行的桌面判定），计划器据此要求它必须在 mac 上跑。可用的 mac 节点只有两台：
  - `self-mac`：可用内存一直在 6.7–6.9 GB 之间，比调度器要求的 7680 MB 少，且另留 2048 MB。机器上占内存的是用户自己在用的程序：Chrome、ChatGPT、VS Code，以及开着约 20 小时的 iOS 模拟器。
  - `wight-mac`：ssh 超时，不可达。

  调度器等满 600 s 后报 `DIST TEST VERDICT: NOT RUN`（exit 75），local_gate 把 tests 项判红，`gate` 写不出来。这个守卫属于目录枚举型（`[scope]`），每条 PR 都会选中，所以 mac 一紧张，所有 PR 的本机门都过不了。托管那一侧又被 BUG-5916 的既有红挡住，两条路同时堵死。
- **[ ] ① 未修复** — 候选方向（待定）：这条守卫的断言其实与宿主平台无关（`desktop` 在三种桌面上取值相同），可以让计划器不把「三种桌面并列的判定」当成「只能 mac」；也可以调低该 suite 的内存估计，或让 mac 节点的内存门槛可配置。
- **[ ] ② 未加自动化测试** —
- **备注**：三次实跑的日志在 `%TEMP%/fushi-local-gate/0bcb75b74bf2/tests.log`、`fcb60ab121d9/tests.log`。
