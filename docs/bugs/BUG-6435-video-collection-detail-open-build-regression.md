## BUG-6435 · 打开视频合集详情页时 UI 线程总耗时比上一批合入前多约 26%
- **报告**：2026-12-24（UI 性能自动检测 `ui_perf.dart check` 查出，用户未单独报告）
- **真实性**：🔎 待定位。`16661edbdb4`（12-23 性能集成 PR #5622 合入前）对 `9eab1d4b9d4`（app 代码同 `3391aefda1d`），真实书库、4 物理核、160 Hz、各 5 次交替启动：`detail-open/video-collection` 的 `buildTotal` 272 → 342 ms，两侧样本完全分开（260～294 对 322～346）。同一场景画面落定反而更快（883 → 712 ms），出帧数约少一半，最长一帧没变（约 34 ms）。详情页自身在这段区间只改了批量读库、封面限尺寸解码和 `zoomFromCard` 参数，来源可能在转场或公共组件，尚未归因。
- **[ ] ① 未修复** — 下一步：`integration_test/video_collection_perf_itest.dart` 带 CPU 采样对比两版。
- **[ ] ② 未加自动化测试** — 复测：`dart tool/ui_perf.dart check --base=16661edbdb4`，看 `detail-open/video-collection` 的 `buildTotal`。
- **备注**：场景推入的是集数最多的合集。

- **复核（#5564，`2b7ee37dac36`）** 本轮无法同条件复现历史差值，保留未修复。Windows Profile，1924×1091、200 Hz、4 个性能核（含 SMT）、4096 MB 上限。同一份只读抽取的固定数据，按套件取成员最多的视频合集。每次启动开 3 次取中位数，独立启动 3 次。`detail-open/video-collection` 的 `buildTotal` 分别为 220.5、208.0、219.8 ms，中位数 219.8 ms。三次的 `settleMs` 中位数 571.4 ms，`buildMax` 中位数 23.6 ms。
- 本机 10 核 16 线程，默认选核函数不支持大小核混合。仅在本地驱动中按 Windows 报告的真实拓扑指定同一组 4 个物理核（掩码 `0xff0`），沿用原测量套件和配额检查。旧端 `16661edbdb4` 构建时原生布局测试程序被本机安全软件占用（`fushi_windows_attached_layout_validation_gate` 先后返回 5、32），未获得配对样本。此次数据与原 160 Hz 测量的环境、素材不同，不据此判定改善或回归。
