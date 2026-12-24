## BUG-6482 · Kavita 推送已被服务器收下但答复丢了，下次打开误弹冲突
- **报告**：2026-12-25（复审 PR #5796 时提出）
- **真实性**：✅ 真 bug。行号按 aaa295ae8a9。基线只在推送成功时前移。服务器收下第 9 页、答复丢失，基线仍是 5，本地读到第 11 页后关书；下次打开 `kavita_progress_resolver.dart:112` 判成两侧都离开了基线。推送前校验认得「本机写过的页」（`RemoteProgressOwnership.writtenSince`），打开裁决和后台对账不认；后台对账还会在本地翻回第 5 页时拿第 9 页盖掉它。
- **[x] ① 已修复** — `resolveKavitaProgress` 接受本机在基线之后写过的页，服务器停在那一页就以它为一致页；EPUB 与漫画的打开裁决、漫画探针迟到对账、后台对账都必须传入写入记录。
- **[x] ② 已加自动化测试** — `kavita_epub_sync_test.dart` 与 `kavita_manga_sync_test.dart`「推送已被服务器收下、答复丢了」、`kavita_progress_refresher_test.dart`「服务器停在本机自己写的页」。
- **备注**：写入记录只在内存里：答复丢失后退出了应用再打开，仍会弹一次冲突，进度不丢，由用户选。
