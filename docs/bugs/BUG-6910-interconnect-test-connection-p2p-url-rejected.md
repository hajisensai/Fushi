## BUG-6910 · 互联「测试连接」对 P2P 地址恒失败
- **报告**：2026-12-30（应用内反馈 -SJ9Vykxi1：P2P 地址测试连接报「WebDAV URL must use http:// or https://」，跨网络不可用）
- **真实性**：✅ 真 bug。存着的地址里 `p2p://` 不能直接拨，真实同步经选路（`interconnect_peer_addresses.dart` `_resolveTransport`）换成本地转发口；`testInterconnectClientUrl`（`fushi/lib/src/sync/interconnect_settings_cli.dart`）却把原始地址交给 `testConnection` → `WebDavOps.normalizeUrl`（`fushi/lib/src/sync/webdav_ops.dart:900`），后者只认 http / https。同类「拿持久地址当 WebDAV 地址」的还有两处：
  - `_bindProvisionalSession`（`fushi/lib/src/sync/interconnect_sync_backend.dart`）把 `p2p://` 行当畸形地址跳过：host 只剩 P2P 地址（直连行停用或删掉）时 `restoreAuth` 返回 false，整个互联按「没配置」处理，隧道一次都不试。
  - `isSameInterconnectEndpoint`（`fushi/lib/src/sync/interconnect_url.dart`）对 `p2p://` 行抛异常：把这种行编辑成直连地址保存不下去。
- **[x] ① 已修复** — 测试连接先经 `resolveInterconnectTransport`（选路与网络检测共用的同一个解析器）换成转发口再测，换不出来报「隧道建不起来」；期限按地址走不走隧道定（隧道 `sessionProbeTimeout` 6 秒，直连仍 2 秒），否则打洞没完成就报超时。暂定会话接受合法的 `p2p://`；端点比较不再套 WebDAV 的 scheme 检查。设置页与 CLI 共用同一个函数，一起修好。
- **[x] ② 已加自动化测试** — `fushi/test/sync/interconnect_p2p_fallback_test.dart`（真实 FushiSyncServer + 真实隧道装配、假端点）：测 p2p 行成功 / 凭据不对报配对失效、首包 2.5 秒仍算通、只配 p2p 地址的 host 会话可用；`fushi/test/sync/interconnect_settings_cli_test.dart`：换口后再探测、换不出口的提示、编辑 p2p 行。
- **备注**：真实跨网络的打洞 / 中继没有验证，修好后请反馈人复测。地址行上的「重新配对」按钮对 `p2p://` 行仍不可用（`_attemptManualPair` 同样先 `normalizeUrl`）：要不要支持经隧道重新配对是功能取舍，本条不改。
