## BUG-5624 · 卡面远程音频代取可被卡片模板脚本拿来请求本机 / 局域网（SSRF）
- **报告**：2026-11-28（#4662 审查中发现）
- **真实性**：✅ 真 bug。导入牌组的卡片模板是第三方 JS，`window.__fushiSrsRemoteAudio.load(urls)` 或直接 `callHandler('onSrsFetchRemoteAudio', [urls])` 都能让宿主替它发 GET。根因：
  - `fushi/lib/src/srs/srs_card_remote_audio.dart:33` `srsIsRemoteAudioUrl` 只看形状（http(s) + 有主机名），`localhost` / `127.0.0.1` / `192.168.x` / 解析到内网的域名都算「公网」；
  - `fushi/lib/src/srs/srs_card_remote_audio.dart:94-109` `srsFetchRemoteAudio` 用 `HttpClient` 缺省自动跟重定向（公网地址 302 到内网照跟），没有地址校验、没有总时限；
  - `fushi/lib/src/pages/implementations/srs/srs_card_face.dart:2973` 生产客户端是 `createAppHttpClient`，建连不钉 IP（DNS rebinding 能在校验后换成内网地址）。
  回给页面的虽然只有像音频的字节，但请求本身已经打到局域网设备上（GET 型 CSRF），`Content-Type: audio/*` 的内网接口还能把内容读回给脚本。
- **[x] ① 已修复** — 复用 AI 联网搜索抓页那套 SSRF 防护，抽成通用的 `packages/fushi_engine/lib/utils/net/public_net_guard.dart`（`isPublicNetUrl` / `isPublicNetTarget` / `isPublicNetAddress` / `pinPublicNetConnections`，web_search 改用它）。`srsFetchRemoteAudio` 每一跳（首地址与每次重定向目标）都过 `isPublicNetTarget`（http(s)、非 localhost/.local/.internal、解析出的每个地址都是公网单播），重定向手动逐跳跟（最多 5 跳，跳到 `file:` / 自定义协议 / 内网一律拒），每个候选 20 秒总时限、32 MB 上限；生产客户端 `srsRemoteAudioHttpClient` 按已校验 IP 建连（走代理时自己发 `CONNECT <IP>`）。
- **[x] ② 已加自动化测试** — `fushi/test/srs/srs_card_remote_audio_test.dart`：缺省判据下本机 / 局域网 / `[::1]` 都不连且服务端一个请求都没收到；域名解析出内网地址拒；重定向到局域网 / `file:` / localhost 拒、站内相对跳转照跟、跳转环封顶；生产客户端在建连时拦下「校验后换成回环」的地址；卡住的服务按时限放弃并试下一个候选。`packages/fushi_engine/test/ai/web_search_test.dart` 覆盖抽出来的判据与钉 IP 建连。
- **备注**：同类出站判据还有两份各自的实现（`packages/fushi_music/lib/src/plugin/plugin_net_guard.dart`、`fushi/lib/src/media/novel/online/lnreader_fetch_bridge.dart`），这次没并进来（不同包、各有放行规则），后续可收编到 `public_net_guard.dart`。
