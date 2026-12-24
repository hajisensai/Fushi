## BUG-6486 · 云端调度工具新增的列目录没进扫描面账本，scan_scope_declaration_guard 判红
- **报告**：2026-12-25（#5803、#5811 的 PR CI 都红在这条，与两者的改动无关；`develop` 811fcb466b7 上就有）
- **真实性**：✅ 既有红。`fushi/tool/cloud_worker.dart` 的 `_nativeSets` / `_filesOf`（行 421、422、525）列目录现为 3 处，`fushi/test/tools/scan_scope_ledger.dart` 的 `kUnscopedListings` 仍记 2；`fushi/tool/test_flow/heavy_analyze_split.dart:132` 的 `heavyAnalyzeParts` 有 1 处追不到根，没有登记。
- **[x] ① 已修复** — 逐处核对后更新账本：前者列的是云端机器 checkout 下 `.git/fushi-dist/native` 与信箱目录，路径运行时给，不是仓库树；后者列调用方给的 app 目录，文件自己已声明 `fushi/*` 与 `fushi/*/**`，选测不会漏。
- **[x] ② 自动化测试** — `fushi/test/tools/scan_scope_declaration_guard_test.dart` 本身就是判据，处数按判据精确相等。
- **备注**：
