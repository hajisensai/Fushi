## BUG-6435 · 打开视频合集详情页时 UI 线程总耗时比上一批合入前多约 26%
- **报告**：2026-12-24（UI 性能自动检测 `ui_perf.dart check` 查出，用户未单独报告）
- **真实性**：🔎 待定位。`16661edbdb4`（12-23 性能集成 PR #5622 合入前）对 `9eab1d4b9d4`（app 代码同 `3391aefda1d`），真实书库、4 物理核、160 Hz、各 5 次交替启动：`detail-open/video-collection` 的 `buildTotal` 272 → 342 ms，两侧样本完全分开（260～294 对 322～346）。同一场景画面落定反而更快（883 → 712 ms），出帧数约少一半，最长一帧没变（约 34 ms）。详情页自身在这段区间只改了批量读库、封面限尺寸解码和 `zoomFromCard` 参数，来源可能在转场或公共组件，尚未归因。
- **[ ] ① 未修复** — 下一步：`integration_test/video_collection_perf_itest.dart` 带 CPU 采样对比两版。
- **[ ] ② 未加自动化测试** — 复测：`dart tool/ui_perf.dart check --base=16661edbdb4`，看 `detail-open/video-collection` 的 `buildTotal`。
- **备注**：场景推入的是集数最多的合集。

### 复核（#5564，`2b7ee37dac36`）

有本地剧集的样本未复现原报告的 26% 增幅，但没有本地剧集的样本能稳定复现打开时 UI 线程总耗时上升。保留未修复状态，两者是否同源待查。

- 套件 `ui_perf_suite_itest.dart` 的 `_detailScenario` 按 `media_collection_items` 的成员数选合集。这次选中 171 个不同键，本地 `video_books` 能匹配的为 0。调用 `loadCollectionEpisodeSlots` 时未提供远端加载器，缺失成员不占槽。仅凭成员数无法保证测到长列表。这个入口调用 `adaptivePageRoute`，`zoomFromCard` 用默认值 false。
- 原样本（0 个可加载成员）打开时 `buildTotal` 从 80.4 ms（76.7～81.5）升至 207.8 ms（203.5～216.7），约 +159%。`settleMs` 为 582.0 → 560.7 ms，`buildMax` 为 24.3 → 24.7 ms。累计耗时的增幅不能解读成等量的开页延迟。
- 仅从独立数据副本排除无本地行的视频成员后，两端选中相同的 46 集。`buildTotal` 为 337.9 ms（330.2～344.8）→ 348.8 ms（340.2～356.7），约 +3.2%，两侧有重叠，未达到回归阈值。`settleMs` 为 719.8 → 710.1 ms，`buildMax` 为 49.6 → 30.0 ms。建议将空合集与按有效剧集数选出的长列表分开测。

两组均在 Windows Profile 下测量，1924×1091、200 Hz、4 个性能核（按实际拓扑固定掩码 `0xff0`）、4096 MB。每份样本两版各启动 7 次，逐对交换先后，每次开 3 次取中位数，再取各次启动的中位数。旧版 `16661edbdb4` 的原生布局测试文件被本机安全软件占用，无法完成该版本整包构建。对照固定为当前版同一个 Windows 宿主与 Flutter 引擎，分别加载两版的 Dart AOT、资源和匹配的引擎库。两边的测量套件相同。结果仅适用于此次应用层对照，不能与原报告的 160 Hz 环境直接拼接。
