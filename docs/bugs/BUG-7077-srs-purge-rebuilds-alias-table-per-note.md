## BUG-7077 · srs-purge-rebuilds-alias-table-per-note
- **报告**：2027-01-01（应用内反馈 bujhOkg9zO：Windows，永久删除两个旧牌组，每 200 条笔记要 5～7 分钟，中途退出后剩下的没清）
- **真实性**：✅ 真 bug，用合成库复现：同样清 200 条，库里 1000 条笔记用 3.8～4.4 秒，4000 条用 14～18 秒，随库的大小线性变慢（没有复习记录、本机 CPU 较快；真实的库更慢）。`native/fushi_fsrs/src/store/gen4/cmd/writes.rs` `purge` 认一条、写一条：每写一条清除，被清的修改就不再算别名的证据，下一条笔记取别名类之前的收尾要整表重算别名（`alias.rs` `alias_purge_flipped` → `rebuild_aliases`），一块 200 条就重算 200 次全库。
- **[x] ① 已修复** — 先把整块笔记的归属与别名类认完，再一口气写下全部清除，整块只收尾固定几次。同一个基准里，4000 条笔记的库清 200 条从 14～18 秒降到约 0.23 秒。别名类按用户点清除那一刻的样子取，不受同一块里前面几条影响。
- **[x] ② 已有自动化测试** — `native/fushi_fsrs/src/store/gen4/cmd/writes_retype_cost_tests.rs` `purging_many_notes_settles_as_often_as_purging_few`（清 48 条与清 2 条的收尾次数相同）；耗时基准 `purge_bench`。
- **备注**：中途退出后剩下的笔记可在「已删除的笔记」页继续永久删除（`fafd177e4a`）；没有做自动续清。没有用反馈人的真实库复测。
