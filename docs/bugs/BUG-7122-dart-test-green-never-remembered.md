## BUG-7122 · `dart test` 的包整批跑绿也从不进逐份缓存
- **报告**：2027-01-02（用户：「引擎包测试缓存：构建产物被误判成外来文件，整批跑绿也不记」）
- **真实性**：✅ 真 bug，原因与报告说的不同：不是 `kDerivedFiles` 的路径前缀漏了 `packages/`，而是 `dart test` 把自己的构建钩子和编译缓存也跑在被记录的进程里。`packages/fushi_engine` 三份测试实测报 `.dart_tool/hooks_runner/pdfium_dart/…/output.json, which it made anew`：钩子每次先读旧的再重写，`SuiteInputs.observe` 对 `SuiteLook.found` 一律拒绝，不看它是不是登记过的产物（`fushi/tool/test_flow/suite_inputs.dart`）。过了这关还有 `.dart_tool/dartdev/`（测试程序的快照）与 `packages/<包>/.dart_tool/test/incremental_kernel.*` 没登记。本机留存的 28 份 `dart test` 记录没有一份能记；同期 `flutter test` 1699 份里 1342 份没有未登记的产物。
- **[x] ① 已修复** — `kDerivedFiles` 分出「运行器自己保持最新」的产物（`renewed`），先读后写与当时没有都不算输入，由什么决定照样进键；补登 dartdev 快照、增量编译缓存、各包的 `build/native_assets`、自成一份依赖的包（`tool/*`）与 `tool/vendored_binaries.json` 里的预编译包。一并堵上两处放开后会出假绿的洞：不在工作区依赖里的包（`fushi_lints`）自己的源码原来不进编译闭包；构建钩子读的东西原来只写死了 `fushi/shaders`，现在没写进 `kHookInputs` 的钩子整次不记。
- **[x] ② 已加自动化测试** — `suite_inputs_test.dart`、`suite_runner_products_test.dart`（Linux 上真跑三种包的 `dart test`，新产物没登记就报出路径）、`suite_inputs_checkout_test.dart`
- **备注**：记录只在 Linux 节点上有，Windows / macOS 本机跑的仍只进整树缓存。
