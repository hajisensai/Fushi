## BUG-7044 · 在 Jellyfin 上点「标为已播放」把本机跳到末尾
- **报告**：2027-01-01（开发者复核登记，反馈 sp2KWGnjkn）
- **真实性**：✅ 真 bug（根因 `fushi/lib/src/sync/media_server_books/media_server_book_position.dart` 的 `serverPositionOf`：把「已读且 ticks 为 0」当成停在末尾，读完状态与位置混成一个值）
- **[x] ① 已修复** — `serverRecordOf` 把「只标了读完」与位置分开；对账时只补 `EpubBooks.completedAt`，位置不动。分文件有声书里隔着标记的后面一条也不再算位置
- **[x] ② 已加自动化测试** — `fushi/test/sync/media_server_books/media_server_book_progress_sync_test.dart`、`media_server_book_position_test.dart`
- **备注**：没有在真实 Jellyfin 服务器上复测
