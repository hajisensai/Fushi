## BUG-2071 · 数据根迁移回滚：混合 rename+copy 的选择性 plan 被整条跳过，已 rename 的顶层项随新根被删
- **报告**：2026-09-03（审查 PR #1180 时在真实代码路径上读出，非用户上报；**未复现**——需要在 macOS 沙箱下真的让部分顶层项 rename 拿到 EPERM/EACCES/ETIMEDOUT）
- **真实性**：✅ 真 bug（既有缺陷，**不是 PR #1180 引入**；PR #1180 只是让 macOS 上 errno 60 更容易走到这条 copy 回退路径，从而更容易踩到它）。根因 `fushi/lib/src/storage/data_root_migrator.dart:653-660`：

```dart
for (final _MovePlan m in done.reversed) {
  if (m.deferredCopy) {
    continue;                    // ← 整个 plan 跳过回滚
  }
  if (m.isSelective) { await _rollbackSelective(m); continue; }
  ...
```

  `deferredCopy` 是 **plan 级的单个 bool**，但选择性 plan（`data_root.part.dart:268-269`
  的共享 `~/Documents` 白名单 → `documentsTopLevelIncludeNames` 非 null → `_MovePlan.isSelective`）
  的顶层项是**逐个**搬的（`data_root_migrator.dart:513-538`）：
  - 一部分同盘 `rename` 成功 → 记进 `plan.movedTopLevelNames`，**源已经从旧根消失**；
  - 另一部分 rename 失败走 copy → `plan.deferredCopy = true`，源保留在旧根。

  只要出现**混合**状态，`continue` 就让整个 plan 跳过 `_rollbackSelective`，
  已经 rename 走的那些顶层项**没有被搬回旧根**。随后 `migrate` 的 catch 调
  `_cleanupCreatedSubtrees(createdSubtrees)`（`:317-318`），而 `createdSubtrees`
  **恒含 `newDocs`**（`:299-302`，无条件项），`_cleanupCreatedSubtrees` → `_deleteIfPresent`
  → `delete(recursive: true)`（`:743`）把新根 documents 子树整个递归删掉
  → 那些已 rename 的顶层项（`fushi_books` 等 Hibiki 自有数据）**永久丢失**。

  `continue` 分支的注释（`:654-658`）写的不变量是「跨盘复制且源尚未删除 ⇒ 源在旧根完好无损」——
  这个前提对**整目录**搬移成立，对**逐项**搬移的选择性 plan 不成立。判据的粒度（plan 级 bool）
  比事实的粒度（顶层项级）粗一层，这是根因。

- **[x] ① 已修复** — 外部 PR #5421（作者 hoangmaituan882-hue）的提交先补上逐项回滚；审查时发现它搬不回时仍会接着递归删掉新子树，另起提交重写回滚：搬移与回滚只认一份逐项账本 `_MovePlan.units`（没动 / 已改名 / 已复制），动手之前先记账，计划级的 `deferredCopy`、`done`、`createdSubtrees` 整棵递归删除全部去掉；改名搬不回就逐个子项搬、再退到复制校验，旧位置已有的内容不覆盖不删；仍搬不回的留在新位置，失败提示逐条写明从哪移回哪（`DataRootMigrationException.retained`，删不掉的副本另列 `leftoverPaths`）。复制的账本细到每个文件，回滚与提交后清旧根都只删账本上的，别的程序放进来的内容不删。占用目标位置前先确认是空位，迁移前就在的同名内容不会被覆盖或当成副本删掉。
- **[x] ② 已加自动化测试** — `fushi/test/storage/data_root_migrator_rollback_fault_test.dart`：整树 / 白名单 / 合并三种计划 × 改名 / 复制 / 混合三种搬法，在第 k 次改名、第 k 次复制、续传改写、提交、第 k 次搬回分别注入失败，跑完逐文件核对「每个文件在旧根或告知用户的新位置至少有一份完整的、目标原有内容不动」；同一份用例在修复前的 develop 实现上会红。`data_root_migrator_test.dart` 另有「一项改名、一项 EPERM 走复制、随后提交失败」的定向用例（原 PR 所写）。
- **备注**：与 BUG-2072 是同一形状（回滚的账本粒度比搬移粗）的两个不同触发面，应一起修。
- **残留**：同盘改名搬到一半时进程被强杀（断电 / 任务管理器结束）不经过回滚，已改名的项会留在新位置、没有记录可续；本条只覆盖进程内的失败。已登记为 BUG-6371（账本落盘、启动时先读账本再开库）。
