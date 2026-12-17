## BUG-6061 · Anki 媒体未传完仍显示同步成功，退出可能丢掉待传附件
- **报告**：2026-12-12（反馈 tQiKov58FE）
- **真实性**：✅ 真 bug。修前 `packages/fushi_engine/lib/anki_sync/anki_sync_session.dart:451–473` 以笔记存在作为删除整条日志的依据，媒体错误只留在空闲状态消息里。设置页 `fushi/lib/src/anki/sync_client/anki_sync_client_section.dart:313–316` 显示同步成功，退出或切号时本地集合可直接清掉。
- **[x] ① 已修复** — 已确认笔记只保留待传媒体状态，不再重放笔记。补传前从日志副本恢复缺失附件，媒体同步成功后清理。设置页显示警告，换号和退出经过既有保护。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/anki_sync_session_test.dart` 覆盖携带音频重启、退出、换号、重建集合与补传，不复活已删除笔记。`fushi/test/anki/anki_sync_client_section_test.dart` 覆盖重启后状态行。
- **回归**：Windows 设置页测试曾在临时目录清理时报 errno 32。原 `anki_sync_client_section.dart:110–121` 在刷新之外又于初始化和每次状态事件后独立读账号，状态已显示时文件仍可能打开。改为会话随状态发布不含凭据的账号信息，关闭等待进行中的刷新。测试以状态事件为准，不靠延时猜测文件句柄关闭。
