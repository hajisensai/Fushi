## BUG-5841 · backup-merge-manga-chapter-states-no-landing-broadcast
- **报告**：2026-12-04（第 3 批收口：章节式漫画章级会话落地后发现，非用户报告）
- **真实性**：✅ 真（窄场景）。章状态的写入已收进 `MangaProgressStore`（`packages/fushi_engine/lib/media/manga/manga_progress_store.dart`：章会话、`landWhere` 落地广播），但备份合并导入仍在 `fushi/lib/src/sync/backup_merge/backup_merge_engine.dart` 里用 SQL 批量写 `manga_chapter_states`，不经仓、不广播：合并导入时若漫画阅读页正开着某章，会话收不到落地，关书 flush 可能把刚并进来的更新章状态盖回去。
- **[ ] ① 未修复** — 根本方案：备份合并按类经各状态表的所有者落地（章状态走 `MangaProgressStore.landWhere`，与互联按章落地同一入口），或在合并事务提交后由所有者按受影响的书统一发一次落地广播；连同 `reader_positions` / 视频进度等同类「合并直写」一并盘点。
- **[ ] ② 未加自动化测试** — 修时补「章会话开着时合并导入一条更新的章状态，关书不盖回」。
- **备注**：第 3 批收口分支 `b3-close`。
