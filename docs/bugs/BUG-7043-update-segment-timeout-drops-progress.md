## BUG-7043 · 更新下载中途网络卡一下，进度归零从头重下
- **报告**：2027-01-01（用户：开发者本机，3.4.2-debug.40431 更新到 3.5.0-beta.42083）
- **真实性**：✅ 真 bug。本机 `error_log.txt`：`21:39:42 UpdateChecker.segmentFailed`，第 1 片全部尝试都是 5 秒没等到响应；同一时刻暂存目录里的分片文件被删，此后只剩单流 `.part` 从 0 开始。
  - 根因 1：`fushi/lib/src/utils/misc/update_checker_download.dart` 的 `_downloadSegmented` 把「网络不通」和「来源分不了片」当成一回事，任何失败都删掉全部分片进度、退单流从头下。
  - 根因 2：`packages/fushi_engine/lib/utils/misc/segmented_downloader.dart` 的 `_runWorkers`，一片试满次数就判整包失败，哪怕别的片还在正常收数据。
  - 同类：上次留有分片进度、这次探针全连不上时，也会退到从 0 开始的单流。
  - 同类（合并审查时发现）：断网时各片几乎同时失败，`_ProgressStore.persist` 并发写同一个进度文件，两份 JSON 叠在一起就读不出来，照样从头下。
- **[x] ① 已修复** — 失败分成「来源分不了片」与「网络不通」：前者才退单流（并报「从头重下」），后者保留分片进度、报失败、下次续传；整包还在前进时，失败的片排回队尾重试。落进度改为排队写、先写临时文件再改名；续不上的旧进度当场删掉。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/utils/misc/segmented_downloader_test.dart`、`fushi/test/utils/misc/update_checker_segmented_download_test.dart`（搜 BUG-7043）。
- **备注**：未在真实断网环境下用安装版复测。原测试「某段持续失败 → 退单流」用连接错误模拟来源不可用，已改成 403 拒绝；连接错误现在按断网处理。
