## BUG-6846 · 复习库还在打开时收到的制卡落进别的库
- **报告**：https://github.com/hajisensai/Fushi/issues/5748
- **真实性**：✅ 真 bug。`packages/fushi_server/lib/src/remote_mining_host.dart` `_resolve` 只认 `ready` 的 profile，把「第一轮同步还没跑完」和「主机没有这份」当成同一件事：点名的退回默认并带 `targetUnavailable`（手机据此把「保存到」重置），默认那份没好时 `ServerSrs.defaultProfile` 又改取下一份可用的，或落进 Anki。AnkiConnect 监听（`server_ankiconnect.dart` `_route`）同一个取法，同样会落错。
- **[x] ① 已修复** — `ServerSrs.isOpening` / `defaultMiningProfile`：配置里、还没有结论的 profile 按「有」算，落点就是它。互联制卡先等它打开（最多 20 秒，短于手机 60 秒的制卡时限），仍没好回 `srs_opening`（transient，不带 `landed` / `targetUnavailable`）；AnkiConnect 回 503「正在打开」。
- **[x] ② 已加自动化测试** — `packages/fushi_server/test/server_srs_mining_test.dart`「复习库还在打开」一组（含乱序交错）、`server_ankiconnect_test.dart`「默认那份还在打开……」。
- **备注**：客户端实况：手机把 JSON `error` 当「主机已收到、没制成」，直接制卡报失败，待发队列补发时标成失败、不再自动重发；404 / 405 才算「确定没送到」留在队列。所以先等再答；没有 Anki helper 且一份都没打开好时仍是 404，不改。扩展见 `errorKind: transient` 留在队列、不计次。已有结论的「用不了」（加密 / 要升级 / 打开失败）沿用 2026-11-08 的拍板：退回默认并如实说；第一轮同步出错、仍停在「打开中」的不算有结论，回失败并带原因。
