## BUG-5676 · legacy-plan-progress-own-poll
- **报告**：2026-12-01（架构审查 downloads-torrent · poll-fanout-full-list 余项）
- **真实性**：✅ 真问题。旧 JSON 下载计划的进度轮询 `fushi/lib/src/media/torrent/anime_download_service.dart:417`（`_startTimer`，活跃 3 秒）仍自起定时器向后端拉列表，没有走快照总线（`TorrentObservationHub`）。本轮已把它的列表请求收窄成只要本轮关心的 hash（等待中 + 待补字幕），各处「找一颗」也统一成 `findTorrentByHash`，但轮询本身仍与管线的 drain 轮询并存。
- **[x] ① 已修复**（已核实合入 `develop @ d0668e7b`：`fushi/lib/src/media/torrent/anime_download_service.dart` 已被整体删除，N1 落地后旧计划轮询路径自然消失）— 方案：旧计划路径由 N1（旧 JSON 计划收编进 Drift 任务）整体删除后自然消失；N1 落地前不另造第二套总线接入，避免双轨。
- **[x] ② 已加自动化测试**（已核实合入 `develop @ d0668e7b`：`fushi/test/media/torrent/torrent_observation_hub_test.dart` 白名单已无 `anime_download_service.dart`）— 计划：N1 删除旧服务时，`torrent_observation_hub_test.dart` 的「直接列全量的调用点只减不增」白名单删掉 `anime_download_service.dart` 一行，守卫即覆盖。
- **备注**：依赖 N1；arch/torrent-state 分支（N3 快照总线）留下的余项。
