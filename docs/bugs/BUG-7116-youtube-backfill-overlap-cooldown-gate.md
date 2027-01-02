## BUG-7116 · 断网加入的 YouTube 视频不补标题和封面；补取重叠、主动刷新被冷却拦住、下载占着封面门
- **报告**：2027-01-02（issue #6306，外部 PR #6411 及其审查）
- **真实性**：✅ 真 bug。YouTube 条目只在入库时取一次标题和封面，失败后没有路径再补。PR 新增的补取另有三处：`youtube_metadata_backfill.dart` `trigger` 每次都新开一轮全库扫描，`_inFlight` 只挡同一条，12 条触发 6 次峰值并发 6、共 22 次请求；`_pullToRefresh` 的触发与自动触发同样受失败冷却限制，离线几次后主动刷新最长 24 小时不起作用；缩略图在进程级 `VideoCoverMutationGate` 里下载（`refreshWebVideoEpisodeBook`、`StreamVideoUrlImporter.importUrl` 同类），且 `downloadVideoCoverToPath` 没有整体超时，慢请求会挡住手选封面与刮削。
- **[x] ① 已修复** — PR #6411：打开、切回、刷新视频库时补取；每个库只有一轮在跑，期间的触发合并成下一轮，轮到某条时重读当前行；主动刷新清掉失败冷却（与 `retryFailedLibraryEnrichment` 同口径）；三处补封面统一为门外下载到暂存文件、门内重读准入再发布（`library/remote_auto_cover.dart`），下载有整体预算。下载远端视频后补封面的两处（互联 host、云盘，`home_video_page.dart` `_addDownloadedVideoCover`）同样改成门外下载、门内发布。暂存文件删不掉（被杀毒占用）只记日志，操作门的 lease 必定释放。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/youtube_metadata_backfill_test.dart`、`fushi/test/media/video/youtube_metadata_backfill_flow_test.dart`、`fushi/test/media/video/youtube_import_cover_test.dart`
- **备注**：直链 / HLS 导入的 ffmpeg 抽帧仍在封面门内（单次用户操作，有 ffmpeg 超时）。没有在真机界面上断网复测。
