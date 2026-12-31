## BUG-6980 · 漫画导入：卷 / 系列按字典序排，全角数字的页名也排错
- **报告**：2026-12-31（应用内反馈 R5-5ZYeLCR / GitHub #6035：本地漫画某些文件命名下页序不对）
- **真实性**：反馈里那种页名（半角数字、补零位数不一）**没有复现**：用 v2.2.4、v2.3.0、v3.4.2 与 develop 的排序各跑一遍，都是自然序。沿同一条导入路径查到两处同类真问题：
  - `packages/fushi_engine/lib/ocr/manga_ocr_folder_job.dart` 自带一份 `naturalCompare`，只认半角数字，`１.jpg`、`１０.jpg`、`２.jpg` 会按 1、10、2 排成页序；书架用的 `media/collections/shelf_sort.dart` 那份早已支持全角，两份实现各走各的。
  - `packages/fushi_engine/lib/media/manga/manga_folder_plan.dart` 的 `_compareIgnoreCase` 按字典序排卷目录、系列目录、`.mokuro` 与压缩包，`第10卷` 会排在 `第2卷` 前面。
- **[x] ① 已修复** — 自然序只留 `shelf_sort.dart` 的 `naturalCompare` 一份：删掉 `manga_ocr_folder_job.dart` 里的第二份，目录计划的全部排序也改用它。
- **[x] ② 已加自动化测试** — `fushi/test/ocr/manga_ocr_folder_job_test.dart`（反馈里的完整文件名、全角数字）、`fushi/test/media/manga/manga_folder_plan_test.dart`（卷目录 / 系列 / 压缩包 2 在 10 前面）。
- **备注**：已导入的卷页序写在各自的 `manga.json` 里，不会自动重排，要重新导入。带 `.mokuro` 的卷页序取自 `.mokuro` 里的页表，不看文件名。
