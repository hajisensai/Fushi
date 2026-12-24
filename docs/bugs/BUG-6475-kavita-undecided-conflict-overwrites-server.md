## BUG-6475 · Kavita 冲突弹窗没选就关掉，关书仍把服务器进度盖掉
- **报告**：2026-12-25（复审 PR #5796 时提出，原有问题）
- **真实性**：✅ 真 bug。行号按 d1883f6b398。`fushi/lib/src/media/kavita/kavita_epub_sync.dart:235` 与 `kavita_manga_sync.dart` 的 `_applyKavitaSync` 对没裁决的冲突照样把会话标成已校验、还记一次同步时刻。关书补报的本地页（`reader_book_session.dart` 的 `releaseKavita`、`manga_kavita_sync_controller.dart` 的 `close`）于是直接推上去：服务器第 50 页、本地第 9 页，点空白关掉弹窗、不翻页关书，服务器就成了 9。记下的同步时刻又让下次不再问，离线重开、清理缓存也按「服务器没动过」把本地页推上去。同一类还有：上次同步后两分钟内的服务器改动，推送前校验按时钟容差当成没动过。
- **[x] ① 已修复** — 没谈拢时把本地停着的页记为不推的落点（`KavitaProgressSync` 的 `heldPage`），用户真翻过页才推；漫画的开章落点可能与本地页不同（读完的章从头看、双页展开），同样不算翻页；探针迟到对账走同一条路。只有两侧一致才记同步基线，所以下次还问。推送前校验有「上次一致的页」就按页比、不看时钟，与打开时的裁决同一判据。
- **[x] ② 已加自动化测试** — `fushi/test/media/kavita/kavita_epub_sync_test.dart`「冲突没裁决（关掉弹窗）：两边原样保留」4 条、`kavita_manga_sync_test.dart`「conflict asks the user」里没裁决的 5 条、`kavita_book_cache_test.dart`「服务器在上次同步后两分钟内被推进」。
- **备注**：旧版本已经给没裁决的书记下的同步时刻认不出来，那些书仍按「两侧都没动过」处理，直到其中一侧再动。清理缓存遇到冲突的书，沿用原设计：不推，删掉本地副本。
