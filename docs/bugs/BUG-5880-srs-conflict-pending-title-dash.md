## BUG-5880 · 冲突中心待裁决笔记标题显示「—」
- **报告**：2026-11-19（用户：应用内反馈 d6njR3G6zE「fushi 互联无法批量操作」，截图里「等你决定的笔记」每一行标题都是「—」；拍板台 d6njR3G6zE 定为按 bug 修）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/srs/srs_conflicts_page.dart`（修前 :813）直接取笔记缓存行的 `sortField`，为空就画「—」，没有任何兜底；同页「扣住的删除」等走的人读名（`SrsDbStore.sortLabelsOf`，`packages/fushi_engine/lib/srs/srs_db_store.dart`）同样只认 `sort_field`，为空时退成原始 ID。`sort_field` 只取笔记类型的排序字段（缺省第一个字段，`native/fushi_fsrs/src/store/caches.rs` `note_row`），排序字段本身为空的笔记（例如 Expression 留空、内容在别的字段）就没有可显示的名字。用户那批行为什么排序字段为空，日志里定不了；修法不依赖原因。
- **[x] ① 已修复** — `sortLabelsOf` 对排序字段为空的笔记退到笔记内容（`_contentLabelsOf`：按笔记类型字段顺序取第一个去标签后非空的字段，与 `sort_field` 同口径、至多 200 个 UTF-16 码元，只读这些笔记的物化视图，一块一条命令，不按条读）；冲突中心「等你决定的笔记」的标题改走同一份人读名（`_PendingNote.label`），不再自己读 `sortField`。人读名只有这一个实现（`sortLabelsOf` 唯一调用方就是冲突中心）。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/srs/srs_note_conflict_resolve_test.dart`「排序字段为空：人读名退到笔记内容」；`fushi/test/srs/srs_conflicts_pending_delete_test.dart`（排序字段为空的待裁决行显示笔记内容、页上没有「—」，MD3 / Apple 各一次）。
- **备注**：未在真机复现（没有用户的库）。
