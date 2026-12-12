## BUG-6128 · 远端制卡选路已探明离线后又串行重拨，阻塞本机暂存
- **报告**：2026-12-12（反馈 CQhDBpCyQy，iOS）
- **真实性**：✅ 真 bug。日志记录已配对 HTTPS 地址由可达转为 2 秒探测超时，未记录一次制卡的分段耗时。修复前 `fushi/lib/src/sync/interconnect_peer_addresses.dart:603-614` 所有探测都失败时仍将带凭据保护的地址交给调用者，`interconnect_host_channel.dart:52,956-1009` 再按地址逐个建连，每条可等 10 秒。`fushi_remote_mining_client.dart:215,466-471` 制卡请求允许整段等 60 秒，`pending_mining_anki_repository.dart:135-149` 等确定未送达后才冻结卡片。
- **[x] ① 已修复** — 查重、制卡沿用同一组选路和跨主机回退，跳过本轮选路已确认网络不通的地址。未探测的老地址、仅不支持 ping 的主机仍照常尝试。没有缩短已发请求的应答时限，写出后结果未知的卡不自动重发。
- **[x] ② 已加自动化测试** — `fushi/test/sync/fushi_remote_mining_client_forward_test.dart` 覆盖多个 HTTPS 地址全离线时不发请求、恢复后可提交，以及另一台主机可用时的回退。
- **备注**：未在原 iPad 复测，不能从现有日志将用户报告的 40 多秒全部归给建连。
