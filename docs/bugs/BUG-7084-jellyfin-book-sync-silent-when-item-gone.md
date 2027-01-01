## BUG-7084 · Jellyfin 上改名 / 移动文件后书类进度静默停止同步
- **报告**：2027-01-01（开发者复核登记，反馈 xgU_zPf8gB）
- **真实性**：✅ 真 bug（根因 `fushi/lib/src/sync/media_server_books/media_server_book_progress_sync.dart` 的 `_reconcileAccount`：条目不在服务器返回里只记进 `_unpushable`，既不提示也不重新找）
- **[x] ① 已修复** — 文件夹有声书按顺序逐个时长相同认回改了名的文件；认不回来的提示一次（记在归属的服务器基线里，重启不重复），条目回来自动接着同步
- **[x] ② 已加自动化测试** — `fushi/test/sync/media_server_books/media_server_book_progress_sync_test.dart`
- **备注**：单文件的书改名后接到新条目要先存下原文件名 / 大小（改库结构），已写进拍板台
