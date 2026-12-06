## BUG-5689 · 字幕主/副两槽的挂载链按「槽 × 后端」成对复制（SubtitleSlotController 未落地）
- **报告**：2026-12-01（架构审计 subtitle-slot-typed-source 的剩余半；H3 `SubtitleTrackRef` 已在 arch/subtitle-track-ref 落地）
- **真实性**：✅ 真（结构缺陷，非单点行为错）。主 / 副字幕没有「槽」这层抽象，每条挂载链写两遍：`fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart` 的 `_applyRemoteSubtitleFileEntry` / `_applyRemoteSecondarySubtitleFileEntry` 等五对主 / 副函数除目标槽外逐行相同；五个 `_apply*PipelineSubtitleWhenDone`（远端原盘 / 远端 / 本地 / 在线流 / 网页，`subtitle.part.dart` 与 `web_source.part.dart`）收尾逻辑相同、「仍是当前集」判据与挂载方式各写一套；菜单、恢复、持久化三条路径各自从不同来源拼候选（BUG-2094 / BUG-3928 的同源）。
- **[ ] ① 未修复** — 根本方案（审计修正版）：app 层 `SubtitleSlotController(slot: primary|secondary)` 两个实例共用 select / restore / off / 管线结果落地；后端差异收进 `SubtitleTrackResolver`（本地 / 互联 / 媒体服务器 / 网页各一个实现，返回 cue 列表、mpv 轨或 OCR 叠加三种可挂载物）；菜单、恢复、持久化都从挂在 `VideoEpisodeSession` 上的 `SubtitleTrackCatalog` 读，五个 PipelineWhenDone 归并成 `catalog.adoptGenerated(result)`。依赖 H2 `VideoEpisodeSession`（arch/playback-kernels 在途），待它合入后按 `SubtitleTrackRef` 做 resolver 的输入。
- **[ ] ② 未加自动化测试** — 落地时补：两个槽走同一实现的单测（主 / 副对称）、resolver 每个后端一组契约测试。
- **备注**：H3 已做完的部分（类型 + 唯一 codec + 全部消费点改 switch + 前缀守卫 `subtitle_track_ref_codec_guard_test.dart`）不在本条范围。
