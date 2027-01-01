## BUG-7082 · Jellyfin 书类进度同步在登录失效后每 15 分钟一直重试
- **报告**：2027-01-01（开发者复核登记，反馈 Rl7nyZjcBz）
- **真实性**：✅ 真 bug（根因 `fushi/lib/src/sync/media_server_books/media_server_book_progress_sync.dart` 的 `reconcile`：所有异常都当成可重试）
- **[x] ① 已修复** — 网关把 401 换成 `MediaServerSignInRejected`；同步器记下被拒的接口实例并让账号休眠，重新登录换了实例才再试；提示一次重新登录
- **[x] ② 已加自动化测试** — `fushi/test/sync/media_server_books/jellyfin_book_gateway_test.dart`、`media_server_book_progress_sync_test.dart`、`media_server_book_sync_service_test.dart`
- **备注**：
