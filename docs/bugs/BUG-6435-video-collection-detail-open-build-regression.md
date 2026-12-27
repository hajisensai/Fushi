## BUG-6435 · 打开视频合集详情页时 UI 线程总耗时比上一批合入前多约 26%
- **报告**：2026-12-24（UI 性能自动检测 `ui_perf.dart check` 查出，用户未单独报告）
- **真实性**：🔎 待定位。`16661edbdb4`（12-23 性能集成 PR #5622 合入前）对 `9eab1d4b9d4`（app 代码同 `3391aefda1d`），真实书库、4 物理核、160 Hz、各 5 次交替启动：`detail-open/video-collection` 的 `buildTotal` 272 → 342 ms，两侧样本完全分开（260～294 对 322～346）。同一场景画面落定反而更快（883 → 712 ms），出帧数约少一半，最长一帧没变（约 34 ms）。详情页自身在这段区间只改了批量读库、封面限尺寸解码和 `zoomFromCard` 参数，来源可能在转场或公共组件，尚未归因。
- **[ ] ① 未修复** — 下一步：`integration_test/video_collection_perf_itest.dart` 带 CPU 采样对比两版。
- **[ ] ② 未加自动化测试** — 复测：`dart tool/ui_perf.dart check --base=16661edbdb4`，看 `detail-open/video-collection` 的 `buildTotal`。
- **备注**：场景推入的是集数最多的合集。
