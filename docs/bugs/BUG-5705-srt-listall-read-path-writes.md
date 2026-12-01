## BUG-5705 · srt-listall-read-path-writes
- **报告**：2026-12-01（架构重构 H5 复审 nit 顺带按类盘点，PR #4735）
- **真实性**：✅ 真问题（与 H5 修掉的视频侧同类）。`packages/fushi_audio/lib/src/audiobook/srt_book_repository.dart:87` `SrtBookRepository.listAll` 每次列出前先跑 `repairMovedPaths()`，读路径会回写库（自愈被旧数据根遗弃的绝对路径）。视频侧同款的 `VideoBookRepository.listForShelf` 已在 H5 删掉，自愈搬进库连接级的 `VideoLibraryMaintenance`（开库时跑一次）。
- **[ ] ① 未修复** — 根本方案：有声书 / 字幕书的路径自愈同样搬成库连接级维护（开库时一次 + 数据根变动时一次），`listAll` 变回纯读。属有声书域，不在 H5 视频库读缓存的范围内。
- **[ ] ② 未加自动化测试** — 落地时加「列出不写库」的拦截器测试（同 `video_library_projection_test.dart` 的 `QueryInterceptor` 写法）。
- **备注**：
