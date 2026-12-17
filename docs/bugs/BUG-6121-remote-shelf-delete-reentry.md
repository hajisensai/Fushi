## BUG-6121 · 书架远端书删除确认后可重复进入删除流程
- **报告**：2026-12-12（反馈 QrvDPU4T5F，Windows，Google Drive）
- **真实性**：✅ 真 bug。截图为无本机副本的云盘删除确认。修复前 `fushi/lib/src/pages/implementations/reader_history/remote.part.dart:834-853` 需要完成云端写墓碑、删文件夹等操作后才刷新。期间原卡可重复操作，重拉清单时 `reader_fushi_history_page.dart:2746-2768` 仍沿用旧快照。互联书和纯字幕有声书同样受影响。
- **[x] ① 已修复** — 书架按来源、条目类型、远端 ID 共享在途删除。确认后即撤下占位，旧菜单也不能重新提交。请求失败即释放并提示，成功时使来源缓存失效，并用请求代次隔离旧快照。新清单中重新上传的书可见。
- **[x] ② 已加自动化测试** — `fushi/test/pages/reader_remote_book_remove_test.dart` 用 Google Drive 假客户端分别阻塞删除请求和清单刷新，校验在途、回滚、再尝试、刷新后卡片与删除次数。
- **备注**：附件日志末段没有删除请求的记录，结论来自截图及代码路径。没有连接真实云盘或删除用户内容。
