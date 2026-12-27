## BUG-6807 · 主机移除一台没有设备钥匙的已配对设备后，它再也配不回来
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5725）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/sync/interconnect_host_runtime.dart` `revokeInterconnectPairedPeer` 对没有设备钥匙的设备写了一条空字符串退役记录；`persistPairedPeer` 见到记录就要求证明身份，而空字符串永远对不上（`FushiPairedPeerRegistration.requireContinuity`），PIN 正确、主机同意也照样拒绝。受影响的是 `fushi_server sync pair` 配对的设备，以及加入设备钥匙之前配对、之后没重配过的 App。
- **[x] ① 已修复** — 没有设备钥匙就不写退役记录；读取时忽略旧版本写下的空记录，下一次保存时清掉。有钥匙的设备被移除后仍然只认原来那把钥匙。`fushi_server sync pair` 补上设备钥匙（与 App 同一个偏好键、同一份实现，同一个数据根换宿主打开时 deviceId 和钥匙都不变）和旧凭据证明，主机那行还在时重复配对也不再被拒。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/sync/interconnect_host_runtime_test.dart`（空记录自愈、有钥匙的照挡、没钥匙的走全新配对）；`packages/fushi_server/test/sync_commands_test.dart` `sync pair` 组（真实 CLI 对真实 HTTPS 主机）。
- **备注**：原测试「轮换凭据只认该行的有效证明」末尾断言「没有钥匙的设备被移除后重配失败」，那就是本 bug，已改成「按全新配对成功，旧凭据不作证明」。
