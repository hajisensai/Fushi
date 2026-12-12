## BUG-6069 · 不同视频同名字幕导入覆盖受管副本
- **报告**：2026-12-12（应用内反馈 K6vbbMhVyA）
- **真实性**：✅ 真 bug（代码路径确证）。旧 `fushi/lib/src/media/video/video_subtitle_attach.dart:110–126` 和 `fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart:2594–2598,5160–5165` 按 basename 先覆盖后解析。重开时 `video_fushi_page.dart:6947–6957` 优先读盘，导致另一视频显示错误台词。
- **[x] ① 已修复** — 主页、播放器、远端及网页档共用临时快照，先解析，再排他认领文件名并发布。只有服务端重拉当前绑定的同一档案时原位替换，落库失败恢复旧副本。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/video_subtitle_attach_test.dart` 并发导入不同视频的同名字幕、损坏重试、同轨重拉写库失败回滚。
- **备注**：修复防止新增覆盖，无法重建过去已经被覆盖的原始文件。
