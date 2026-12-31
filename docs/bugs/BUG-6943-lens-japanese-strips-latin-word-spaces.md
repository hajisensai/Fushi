## BUG-6943 · Google Lens 识别语言为日语时，英文单词之间的空格被删掉
- **报告**：2026-12-30（用户：反馈 q1aeUzHshm，应用外截屏识字）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/manga/ocr/google_lens_protocol.dart:680`（修复前的 `_normalize`）在识别语言为 `ja` / `zh` 时删掉行内全部空白；Lens 的语言默认就是日语，画面里的英文整句粘成一串，查词认不出词界。BUG-4179 只补了行与行之间的空格。
- **[x] ① 已修复** — 改用 `mangaOcrStripCjkSpaces`（`packages/fushi_engine/lib/ocr/manga_ocr_text_join.dart`，与行界补空格同一份脚本判据）：空白两侧最近的字都是西文、且至少一侧是字母才保留一个空格，日文 / 中文之间、数字之间照旧去掉。漫画、应用外截屏、视频暂停识字共用这一处解码。
- **[x] ② 已加自动化测试** — `fushi/test/media/manga/ocr/google_lens_protocol_test.dart`「Japanese decode keeps spaces between Latin words only」与逐字框偏移不错位的用例。
- **备注**：盘点过的同类：大模型识字（`_joinMangaAiOcrSegments`）本来就保留西文空格。已经缓存的漫画页文字不会自动改，要重新识别该页。
