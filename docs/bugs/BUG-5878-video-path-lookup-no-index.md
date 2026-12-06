## BUG-5878 · 视频按路径查行没有索引，根外路径按原样存、写法不唯一
- **报告**：2026-12-06（批 7 `arch/b7-verify-landed` 修 BUG-5785 时发现的遗留）
- **真实性**：✅ 性能 / 数据形态遗留（不是错误结果）。根因：
  - `video_books.video_path` 没有索引（`packages/fushi_core/lib/src/database/tables.dart` `VideoBooks`，v183 前是绝对路径、一直没建）。BUG-5785 把入库判定改成按需查后，`FushiDatabase.videoBooksAtStoredPaths`（`database_prefs_media.part.dart`）的等值查是 SQLite 内的表扫描——不再把整表读进 Dart、不逐行归一，但每个新文件仍扫一遍表。
  - 根外路径（`ExternalPath`）按写入方给的原样存（`packages/fushi_core/lib/src/storage/stored_path_mapper.dart` `classify` 第 3 / 4 步都没认上时 `return ExternalPath(value)`），同一文件可能有反斜杠 / 正斜杠 / 带 `.` 段几种写法；按路径查只能把常见写法都列出来查（`video_library_intake.dart` `_AdmissionBatch._storedSpellingsOf`），混写分隔符的旧行查不到。
- **[ ] ① 未修复** — 根本方案（要升 schema，交拍板台排期）：v185 给 `video_books(video_path)` 建索引；`classify` 对根外的绝对路径存规范形态（与 `_tryCanon` 同一归一），迁移一次把存量 `ExternalPath` 行改写成规范形态，之后按路径查只有一种写法、`_storedSpellingsOf` 收成单一 `toStored`。
- **[ ] ② 未加自动化测试** — 随 ①：混写分隔符的根外旧行被认回；按路径查走索引（`EXPLAIN QUERY PLAN` 断言 `USING INDEX`）。
- **备注**：同类整表读 + 逐行归一还有 `VideoBookRepository.findByVideoPath` / `videoPathIndex`（`packages/fushi_engine/lib/media/video/video_book_repository.dart`）及其调用方（首页打开视频、互联下载任务、合集详情页批量导入、下载管线整理阶段），① 落地后一并改成按需查。
