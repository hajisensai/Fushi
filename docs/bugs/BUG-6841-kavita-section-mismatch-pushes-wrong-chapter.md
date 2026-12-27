## BUG-6841 · Kavita 书两侧章数对不上时仍会推错位的章号，缓存还清不掉
- **报告**：2026-12-25（复审 PR #5796 时提出）
- **真实性**：✅ 真 bug。行号按 aaa295ae8a9。章数核对只在打开时做（`fushi/lib/src/media/kavita/kavita_epub_sync.dart:146`）。清理 / 淘汰 / 移除下载的 `kavita_book_service.dart` `_settleProgress` 不核对：服务器没有进度时把错位的章号推上去（原有）；有进度时推送被拒、书永远保留，而打开时又直接不同步，用户没有裁决机会（PR #5796 引入）。打开时没拉到（离线 / 超时）、之后恢复的会话也不再核对，照推。手动标已读按服务器章数落位置，会指到副本里没有的章。
- **[x] ① 已修复** — 核对收进 `KavitaProgressSync`：页数没和服务器核对过的会话，首次推送前先问 `chapter-info`，对不上就停推并告诉用户；连不上或报错（500 / 404）算没问到，不算未知。`_settleProgress` 走同一处，章数对不上单独归为「永远同步不了」（`keptUnsyncable`）：自动淘汰只保留，清理缓存与移除下载会弹框说明，用户确认放弃本机进度才删，而且只处理弹框时列出的那批。章数现场问，不改绑定的持久化格式。标已读落到本机副本的最后一章。
- **[x] ② 已加自动化测试** — `fushi/test/media/kavita/kavita_book_cache_test.dart`「服务器章数与本机副本对不上」7 条、`kavita_epub_sync_test.dart`「打开时没拉到、之后才发现章数对不上」、`kavita_chapter_mark_test.dart`「标已读而服务器章数更多」、`fushi/test/pages/kavita_discard_unsyncable_dialog_test.dart` 3 条。
- **备注**：用户可见变化：清理缓存 / 移除下载遇到这类书会多问一次。服务器答了但给不出页数时照旧放行。
