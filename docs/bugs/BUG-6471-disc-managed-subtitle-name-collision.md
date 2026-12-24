## BUG-6471 · 两张日文原盘的托管字幕撞名，第二张补不上字幕
- **报告**：2026-12-25（审查 PR #5771 时发现，与 BUG-6444 同一机制）
- **真实性**：✅ 真 bug（测试复现）。`packages/fushi_engine/lib/media/video/subtitle/video_subtitle_backfill.dart` `managedDiscSubtitleStem` 把 bookUid 的非 ASCII 字符逐个换成 `_`，标题字数相同的两张日文盘得到同一个主干，而托管目录 `video_subtitles/` 是扁平的。第一张补过字幕后，第二张在 `_existingSubtitles` / `LibrarySubtitleFill._coveringFiles` 里看到别人的文件，被当成「已有字幕」，不再补。
- **[x] ① 已修复** — 主干改为可读前缀（截到 60 字符）+ bookUid 全串的哈希，不同的盘不再同名。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/subtitle/video_subtitle_backfill_disc_test.dart`（两张盘各自补得上）、`library_subtitle_fill_test.dart`（已登记的旧名文件仍算已有字幕）。
- **备注**：旧名文件从文件名分不出是哪张盘的，不按名字认领；已登记成字幕源的照登记的路径继续使用。没登记过的旧名文件不再算数，整库补字幕时会为那张盘重新找一份。
