## BUG-5761 · 并行 bug.dart new 在 Windows 上偶发读不到 docs/BUGS.md（writeIndex 与另一进程的改名覆盖交错）
- **报告**：2026-12-02（fix/wave4-merged-nits 验证时发现：7 个测试套件同时跑时 `bug_tool_number_pool_test`「并行抢号：同时起 8 个 bug.dart new 进程」一次红）
- **真实性**：✅ 偶发，负载下出现。报错 `PathNotFoundException: Cannot open file, path = 'docs/BUGS.md'`，栈 `writeIndex`（`tool/bug.dart` 里 `file.readAsStringSync()`）← `cmdReindex` ← `writeNewBug`。根因：`writeFileAtomically`（`tool/bug.dart`，先写 `.tmp` 再 `renameSync` 覆盖）只保证 POSIX 上读者看到完整旧 / 新内容；Windows 上改名覆盖（MoveFileEx REPLACE_EXISTING）期间目标名有短暂不可打开的窗口，另一个 `new` 进程的 `writeIndex` 正好在窗口里读就抛。多个进程各自「读 BUGS.md → 重建 → 写回」也没有互斥（后写者覆盖先写者，靠「各自都从 docs/bugs/ 全量重建」才不丢行）。单跑该用例 4/4 绿。
- **[ ] ① 未修复** — 根本方案：索引重建（读 marker 外原文 → 重建 → 写回）放进跨进程互斥（`.git/` 下锁文件 + `RandomAccessFile.lock`），与 `new` 的号池预留同一套锁目录；不加读重试。
- **[ ] ② 未加自动化测试** — 现有 `fushi/test/tools/bug_tool_number_pool_test.dart`「并行抢号」即复现用例（负载下偶发）；修时补一条起多进程并发 reindex、断言全部退出 0 的用例。
- **备注**：与 `merge-index` 合并驱动无关（驱动只读写 git 给的临时文件）。
