## BUG-5643 · 内嵌 torrent worker 仍手写错误信封（失败只剩文本），没走 fushi_isolate_reply
- **报告**：2026-11-30（PR #4679 返修六轮迁 BUG-5640 时按类盘点全部 `Isolate.spawn`，新盘出这一处）
- **真实性**：✅ 真问题。`packages/fushi_engine/lib/media/torrent/embedded_torrent_worker.dart` 的 `_serveWorker` 把命令失败压成 `'$e'` / `'$s'`（`_Response(id, value, error, stack)`），宿主 `_onResponse` 统一重建成 `EmbeddedTorrentWorkerError(text)`。它 `extends Error`，所以原生库加载失败不会落进 `on Exception`（「只接业务异常」的前提没破），但原错误的类型与字段丢了；宿主侧另有一份手写 pending 表与「isolate 意外退出」收尾，和共享包重复。
  - 同一轮盘点里的 `aacs_stream_relay.dart`（启动失败在 worker 里只回 `AacsUnitDecryptException` 原对象或空表）是**有意脱敏**：注释写明路径、bearer URL、密钥字节都不许跨 error / log 边界，不按信封迁，登记在 `fushi/test/build/isolate_reply_alignment_guard_test.dart` 的 `_kNotRequestReply`。
- **根本方案**：worker 侧 `IsolateReply.sendValue` / `sendError`，宿主侧 `PendingIsolateReplies`（onExit → `failAll`）；`EmbeddedTorrentWorkerError` 删掉，两处按它分流的调用方（`embedded_torrent_host_client.dart:334` `_onView`、`fushi/lib/src/models/app_model.dart:9393` `_torrentNetworkTick`）改成「业务失败 `on Exception` 记日志回 fallback、`Error` 照常抛」，并补「worker 里抛 X → 宿主拿到同一个 X」的行为测试。
- **[ ] ① 未修复** — 要同时改 torrent 两处调用方的分流口径（现在它们把一切命令失败都当可恢复），属于行为变化，超出 PR #4679（查词文档流）能在本轮验证的范围；守卫 `_kNotRequestReply` 里这一行指向本 BUG，修完删行。
- **[ ] ② 未加自动化测试** — 修时补 worker 行为测试，并删掉守卫登记项（守卫会因登记项失效判红提醒）。
- **备注**：共享包的行为测试见 `packages/fushi_isolate_reply/test/isolate_reply_test.dart`。
