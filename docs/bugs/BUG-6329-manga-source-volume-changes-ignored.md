## BUG-6329 · 已入库的漫画卷在来源里加页 / 换图后重扫不更新
- **报告**：2026-12-22（应用内反馈 deFNprtjZ6）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart` 每条漫画导入路径（本地 / 远端 × 散图目录 / 压缩包 / mokuro）认出这一卷已在索引里就直接返回，只有「正文丢了」才重导；从来不看来源内容变没变，也从不给漫画写 `source_entries.unit_signature`。往已入库的散图文件夹里加图、换掉压缩包，重扫都没有反应。
- **[x] ① 已修复** — 漫画卷有了内容签名（散图：每页相对路径 + 大小 + 修改时间；单文件卷与 mokuro：载体与图片清单），记在 `unit_signature`；签名变了就在原书上重建页表。旧页按图片内容配对，已有 OCR、阅读进度、书签、收藏句跟着页走，插页 / 改名后位置不错位（`manga_volume_update.dart`、`MangaImporter._rebuildInPlace`）。没有签名的存量行：散图与旧版 mokuro 比页清单，单文件卷比文件修改时间是否晚于入库时间。「仅索引」来源里已下载过的卷变了走重取。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/library_scan/manga_source_volume_update_test.dart`。
- **备注**：PDF 漫画卷不能就地更新，变了只提示一次、需要移除后重新导入。更新后新增的页不会自动 OCR。真实 SFTP / WebDAV 服务器与真机没有复测。
