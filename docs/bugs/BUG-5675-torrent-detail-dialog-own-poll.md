## BUG-5675 · torrent-detail-dialog-own-poll
- **报告**：2026-12-01（架构审查 downloads-torrent · poll-fanout-full-list 余项）
- **真实性**：✅ 真问题。种子详情对话框 `fushi/lib/src/pages/implementations/torrent_detail_dialog.dart:168` 仍自起 `Timer.periodic` 每 2 秒轮询；本轮已把它的总览快照改成按 hash 只要一颗（`findTorrentByHash`），但 peers / trackers / 文件优先级 / 会话状态这几个 tab 的详情查询仍各自按定时器拉，没有进快照总线（`TorrentObservationHub`）。对话框打开期间与管线、面板的轮询叠加。
- **[ ] ① 未修复** — 方案：总线按「绑定 + 种子 + 详情面」增加按需订阅的观测键（有订阅者才拉、最后一个取消即停），对话框订阅而不自起定时器；需要先给详情查询定义可合流的 lister 形状。
- **[ ] ② 未加自动化测试** — 计划：对话框打开时 fake 后端的详情查询次数只随总线节拍增长、关闭后不再增长。
- **备注**：arch/torrent-state 分支（N3 快照总线）留下的余项。
