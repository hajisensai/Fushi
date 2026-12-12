## BUG-5705 · srt-listall-read-path-writes
- **报告**：2026-12-01（架构重构 H5 复审 nit 顺带按类盘点，PR #4735）
- **真实性**：✅ 真问题（与 H5 修掉的视频侧同类）。`packages/fushi_audio/lib/src/audiobook/srt_book_repository.dart:87` `SrtBookRepository.listAll` 每次列出前先跑 `repairMovedPaths()`，读路径会回写库（自愈被旧数据根遗弃的绝对路径）。视频侧同款的 `VideoBookRepository.listForShelf` 已在 H5 删掉，自愈搬进库连接级的 `VideoLibraryMaintenance`（开库时跑一次）。
- **[x] ① 已修复**（PR #4730，提交 `0a9a09bd19`「书架列书只读库，路径体检移到后台 isolate」）：`SrtBookRepository.listAll`（`packages/fushi_audio/lib/src/audiobook/srt_book_repository.dart:89`）只剩 `getAllSrtBooks` + 映射，读路径不再自愈回写；断链自愈收成 `healPaths`，由书单的体检 provider（`fushi/lib/src/media/sources/reader_fushi_source.dart:130` `srtBookPathHealthProvider`）在后台跑。与原方案的差别：自愈没有搬成「开库时一次」的库连接级维护，而是随书单触发——不经书架直接起播时自愈不到的缺口另记 BUG-5708（根本方案随拍板台 `design-arch-stored-path` 一起做）。
- **[x] ② 已加自动化测试** — `fushi/test/media/audiobook/srt_path_relocate_repair_test.dart`「BUG-5705: listAll issues no write statement…」：库连接挂 `QueryInterceptor` 记下每条写语句（插入 / 更新 / 删除 / 批量 / 自定义），行指着被遗弃的旧数据根时调 `listAll`，断言零写语句且返回原值；同文件「listAll only reads the table…」从行为侧钉住「列书不自愈、`healPaths` 才修」。
- **备注**：
