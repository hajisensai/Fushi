## BUG-5830 · 播放列表条目的逐集 positionMs 是没有写入方的死字段，video_position_restore 集成测试按它断言必红
- **报告**：2026-12-04（第 3 批 path-value-typed 复审沿代码路径发现，非用户报告）
- **真实性**：✅ 真问题。`playlist_json` 每集的 `positionMs` 在 v182 与 v183 都没有写入方：唯一的写口 `VideoBookRepository.updatePlaylistJson`（v182 `packages/fushi_engine/lib/media/video/video_book_repository.dart:899`、batch3 基线 `:1295`）全仓没有调用方，m3u8 `PlaylistEntry.updateEntryPosition` / `copyWith(positionMs:)` 只有单测在用；所有生产构造点（`parseM3u8`、原盘导入、下载流水线 `video_download_pipeline_service.dart`、IPTV `toPlaylistEntry`）都写 0。逐集进度实际在 `video_progress` 表（v183 H1，键 `(视频身份, 集号)`）。`fushi/integration_test/video_position_restore_test.dart:142` 却断言退出后 `playlistJson![0].positionMs > 1000`——没有代码会把它写成非 0，这条集成测试必红；拆集导入的 `_adoptPlaylistEntryPosition`（把条目自带的 `positionMs` 记成断点）同样永远走不到。
- **[x] ① 已修复**（第 3 批 path-value-typed，PR #4867）— 选「删死字段、断言改按真相源」，不补写入代码（补写会造出与 `video_progress` 并行的第二份逐集进度）：
  - 删 m3u8 `PlaylistEntry` 的 `positionMs` / `toJson` / `fromJson` / `copyWith` 与 `updateEntryPosition`（只留 m3u8 解析与导入要的标题 + 路径），删 `StoredPlaylistEntry.positionMs` / `copyWith` 与 `_adoptPlaylistEntryPosition`；
  - 库里已有的 v182 条目里的 `positionMs` 不改写：`StoredPlaylistEntry` 读出时带库里原值，写回原样（换路径走 `withPath`，别的字段与键序不变）；
  - `video_position_restore_test.dart` 改按 `repo.progress.read(VideoProgressKey(bookUid))`（第 0 集的进度键）断言。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/video_book_repository_test.dart`「playlistJson 读改写…」（含 `positionMs` 的库内原文经 `withPath` 改一集写回逐字不变）、`packages/fushi_engine/test/media/video/organize/video_filename_organize_test.dart`、`fushi/test/media/source_library/source_scan_integrity_test.dart`（搬文件换路径，条目别的字段原样）；集成测试本身按要求不在本批真机跑。
- **备注**：真机 / 模拟器验证用户已取消，本条只做到单测与集成测试改写。
