## BUG-6483 · 开着 4K / HDR 筛选离开视频页，全库探测与整页重筛不停
- **报告**：2026-12-25（PR #5812 独立审查实证）
- **真实性**：✅ 真 bug，原有、被 BUG-6476 的「全库探完」放大。
  - `home_video_page.dart` 的 `_onFiltersChanged` 只判 `mounted`，需求只在 dispose 时撤；而视频 tab 切走后仍保活，播放页 / 详情页只是盖在上面，都不 dispose。于是全库探测继续占着 ffprobe，每个结论都让看不见的页面整页重建。违反 `BaseModuleTabPageState.isShownToUser` 的约定（BUG-4895）。
  - 可见时也过量：控制器订阅的是规格服务的通用通知，每个结论（不管命不命中）都整页重建；页面在规格筛选开着时又绕过 `_orderedMemo`，每次重建都对全库重判。
  - 修前红：盖住 / 切走 tab / 退到后台后仍把 12 个文件探完（应停在在跑的 2 个）；200 个命中的文件重筛 200 次；20 个不命中的重筛 20 次。
- **[x] ① 已修复** — 需求支持 `pause()` / `resume()`，控制器 `setActive` 由页面的 `isShownToUser` 与 app 前后台驱动：不在眼前不出队，要重筛只记一笔，回来时没探成的再试一次并补一次重筛。控制器改听自己那份需求的 `onSettled`：没有结论的本来就不命中，只有新命中才重筛，并按条数成批（1、2、4……32，这一轮收尾时立即筛），没有定时器。派生重新走 `_orderedMemo`，键里加结论代次 `specResultsRevision`。
- **[x] ② 已加自动化测试** — `test/pages/home_video_spec_filter_visibility_test.dart`（真页面 + 真服务，三种离开方式）、`test/media/video/video_library_filter_controller_test.dart`（BUG-6483 各条）。
- **备注**：
