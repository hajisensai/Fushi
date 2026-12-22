## BUG-2072 · 数据根迁移回滚：搬移途中抛错的 plan 从未进 done，已 rename 的顶层项随新根被删
- **报告**：2026-09-03（审查 PR #1180 时在真实代码路径上读出，非用户上报；**未复现**）
- **真实性**：✅ 真 bug（既有缺陷，**不是 PR #1180 引入**）。根因 `fushi/lib/src/storage/data_root_migrator.dart:312-316`：

```dart
for (final _MovePlan m in moves) {
  await _moveTree(m, progress, deferredSourceDeletions);
  done.add(m);            // ← 抛错时根本没进 done
}
```

  `done.add(m)` 在 `_moveTree` **返回之后**才执行。一个 plan 搬到**一半**抛错（`_moveTreeSelective`
  里任意一项 rename 的 `rethrow`、`_copyTreeVerified` 的字节校验失败、目标写失败……），
  这个 plan 就不在 `done` 里，`_rollbackMoves(done)`（`:307`）压根不会看它 ——
  已经 rename 走的顶层项（源已从旧根消失）**没有被搬回**。

  随后同一个 catch 里的 `_cleanupCreatedSubtrees(createdSubtrees)`（`:317-318`）
  把恒在列表里的 `newDocs`（`:299-302`）递归删掉（`:743` `delete(recursive: true)`）
  → 那些项**永久丢失**。与 BUG-2071 同形状、同后果，只是触发面不同：
  BUG-2071 是「plan 搬完了但 `deferredCopy` 让回滚跳过」，本条是「plan 没搬完所以根本没进账本」。

  注意这条**不需要**沙箱/权限特例：搬移阶段任何一次 rethrow 都能触发。

- **[x] ① 已修复** — 外部 PR #5421（作者 hoangmaituan882-hue）的提交先补上逐项回滚；审查时发现它搬不回时仍会接着递归删掉新子树，另起提交重写回滚：搬移与回滚只认一份逐项账本 `_MovePlan.units`（没动 / 已改名 / 已复制），动手之前先记账，计划级的 `deferredCopy`、`done`、`createdSubtrees` 整棵递归删除全部去掉；改名搬不回就逐个子项搬、再退到复制校验，旧位置已有的内容不覆盖不删；仍搬不回的留在新位置，失败提示逐条写明从哪移回哪（`DataRootMigrationException.retained`，删不掉的副本另列 `leftoverPaths`）。复制的账本细到每个文件，回滚与提交后清旧根都只删账本上的，别的程序放进来的内容不删。占用目标位置前先确认是空位，迁移前就在的同名内容不会被覆盖或当成副本删掉。
- **[x] ② 已加自动化测试** — `fushi/test/storage/data_root_migrator_rollback_fault_test.dart`：整树 / 白名单 / 合并三种计划 × 改名 / 复制 / 混合三种搬法，在第 k 次改名、第 k 次复制、续传改写、提交、第 k 次搬回分别注入失败，跑完逐文件核对「每个文件在旧根或告知用户的新位置至少有一份完整的、目标原有内容不动」；同一份用例在修复前的 develop 实现上会红。`data_root_migrator_test.dart` 另有「同一计划前一项已改名、后一项抛不可回退错误」的定向用例（原 PR 所写）。
- **备注**：与 BUG-2071 是同一根因家族（回滚账本与搬移动作不同粒度/不同时机），应一起修。
- **残留**：同盘改名搬到一半时进程被强杀（断电 / 任务管理器结束）不经过回滚，已改名的项会留在新位置、没有记录可续；本条只覆盖进程内的失败。已登记为 BUG-6371（账本落盘、启动时先读账本再开库）。
