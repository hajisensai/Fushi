## BUG-7059 · TXT 书换分章写法后，有声书字幕的章节文件名还指着旧章
- **报告**：2027-01-01（开发者复核登记，反馈 GNjJeFepZz）
- **真实性**：✅ 真 bug（根因 `packages/fushi_engine/lib/media/audiobook/text_split_anchor_remap.dart` 的 `_remapCues`：只改 `textFragmentId`，`chapterHref` 没改，按章节文件名取字幕的地方会落到别的章）
- **[x] ① 已修复** — 新旧章文件名对照收进同一个 `TextSplitRemapper`，迁字幕时两列一起改；不是正文章名的（如 `srt://default`）不动
- **[x] ② 已加自动化测试** — `fushi/test/media/audiobook/text_split_anchor_remap_test.dart`
- **备注**：
