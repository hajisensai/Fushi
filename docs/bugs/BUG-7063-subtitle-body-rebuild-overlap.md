## BUG-7063 · 同一本字幕书并发重建正文，书内锚点被搬两次
- **报告**：2027-01-01（开发侧复核发现，反馈 myykoZPFY1）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/audiobook/standalone_subtitle_book.dart` 的 `rebuildGeneratedSubtitleBody` 先读旧正文、再替换、再按旧正文迁锚点，中间没有互斥。本机换字幕与互联收包同时重建同一本书时，两趟读到同一份旧正文，后一趟把前一趟已经迁到新坐标的阅读位置 / 书签 / 收藏句当旧坐标再迁一次，落到别的句子上；两趟还共用同一个临时 EPUB 文件名。
- **[x] ① 已修复** — 重建按书串行（`packages/fushi_engine/lib/foundation/keyed_serial.dart`），后到的一趟在前一趟整趟做完后才读旧正文；不同书互不等待。
- **[x] ② 已加自动化测试** — `fushi/test/media/audiobook/subtitle_body_rebuild_serial_test.dart`（真实生成 + 落盘 + 迁移，并发两趟）、`packages/fushi_engine/test/foundation/keyed_serial_test.dart`。
- **备注**：正文已替换、锚点还没迁完时进程被杀，锚点仍留在旧坐标。补上要落盘「迁移未完成」的标记，属于持久化格式改动，不在这一单里。
