## BUG-5784 · E3 有声书来源成员 media_uid 仍是正文 epub uid，待 I1 落地换成 audiobook_id
- **报告**：2026-12-02（第 3 批 E3 复审 #4802：落地偏离设计 §3.3，只写在 PR 正文里没人接）
- **真实性**：✅ 设计偏离（交接项）。设计 §3.3 要求有声书来源的 `source_entries.media_uid` = `audiobook_identities.audiobook_id`（回填时 `i1/identity` 已跑）。E3（PR #4802）落地时 I1（PR #4798，`audiobook_identities` 与 `audiobooks` / `srt_books.audiobook_id` 列、身份触发器）还没进 `integration/batch3`，两边只能先用正文书 `epub_books.uid`：
  - 运行期：`packages/fushi_engine/lib/media/library_scan/audiobook_source_scan.dart` 新书认领 `index.put(rel, uid)`（`uid = bookUidForKey(db, bookKey)`，约 155-161 行），对账 `pruneAudiobookSourceRows`（`packages/fushi_engine/lib/media/source_library/book_library_prune.dart`）按这个 uid 找正文行；
  - 回填：`packages/fushi_core/lib/src/database/migrations/v183/e3_backfill.dart` 的书 / 漫画 / 有声书 / 游戏分支（`case 'book' || 'manga' || 'audiobook' || 'game'`）原样搬 v182 扫描索引里的 uid。
  两边同口径，所以眼下不会出「第一次扫描把存量当新书」的错；偏离的是身份口径，不是正确性。I1 #4798 的改动清单不含这两处，两条 PR 各自合并后没人负责换。
- **[ ] ① 未修复** — 负责：E3（#4802 的后续提交，或 I1 合入 `integration/batch3` 后的第一条 E3 跟进 PR）。做法（一次换齐，两边同口径）：
  1. 扫描器认领改用 I1 的身份解析口径：新书 / 独立字幕书落库后读本行 `audiobooks.audiobook_id` / `srt_books.audiobook_id`（I1 触发器在插入时写好），`media_uid` 记它；对账按 `audiobook_id` 反查正文行与字幕书行再删。
  2. 回填 `audiobook` 分支把索引里的 epub uid 经 `epub_books.uid → book_key → audiobook_identities`（或独立字幕书 `srt_books.uid`）换成 `audiobook_id`；换不出的（书已删）按 v182 读法丢弃。
  3. 补回填断言（夹具有声书来源 5 的 `MangaDrama` 行 `media_uid` = 对应 `audiobook_id`）与扫描器同口径断言。
  清理条件：I1 #4798 合入 `integration/batch3`；必须在 `integration/batch3` 整批合入 `develop` 之前做完（本批只有一次迁移，回填口径过了发版就改不了）。
- **[ ] ② 未加自动化测试** — 随 ① 补：`packages/fushi_core/test/migration_v183/e3_backfill_test.dart` 有声书行断言改成 `audiobook_id`；`packages/fushi_server/test/library_scanner_audiobook_test.dart` 断言成员行 `media_uid` = 行上 `audiobook_id`。
- **备注**：PR #4802 正文「需要拍板 / 偏离设计之处」第 2 条指向本条。
