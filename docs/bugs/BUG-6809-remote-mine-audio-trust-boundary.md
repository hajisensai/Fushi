## BUG-6809 · 已配对设备能借制卡请求读主机文件、让主机请求内网地址
- **报告**：2026-12-24（https://github.com/hajisensai/Fushi/issues/5733）
- **真实性**：✅ 真 bug（已在旧代码上复现：`fields.audio` 填主机文件路径，落卡侧读到了文件内容）。`packages/fushi_engine/lib/sync/fushi_remote_api_handlers.dart` `resolveRemoteMineWordAudio` 对不是本机 token 的 `fields.audio` 原样放行，`buildForwardedMineResponse` 根本不看它；落卡侧（`packages/fushi_anki/lib/src/anki_local_media.dart` `materializeAnkiWordAudio` 等）把 `data:` 以外的值当本机路径打开，或当 URL 直接 GET、跟重定向、不限大小。同一写法还在 `/api/anki/source/prepare` 和 `/api/game-stream/mine`（后者只挡了路径，没挡 URL）。BUG-2778 备注 ③ 登记过 `/api/mine/forward`。
- **[x] ① 已修复** — 四个入口都过同一个 `landPeerWordAudio`，落卡侧只会收到自包含的 `data:` URI 或随附的字节：`data:` 原样；本机 token 换成字节（过期按词条重查）；http(s) 只从公网下载（`public_word_audio_fetch.dart`，每次建连含重定向都按 `public_net_guard.dart` 核对地址，限 16 MB / 20 秒）；其余退到本机自己的音频源按词条查，查不到就置空并在回包的 `message` 里说明。判断放在请求体解析之后，表单编码过的路径绕不过去。
  手机 / 电脑经互联制卡时，单词音频的 http 地址改由客户端自己下载后随卡带走，局域网里、只有客户端够得着的音频源照样能用。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/sync/peer_word_audio_test.dart`（四个入口 × 路径 / `file://` / 编码过的路径 / 内网地址 / 伪装成 token 的地址，内网假服务零请求；重定向到内网被拒；正常引用照落）；`fushi/test/sync/fushi_api_server_extension_endpoints_test.dart`；`fushi/test/anki/remote_mining_anki_repository_test.dart`（客户端下载后带走）。
- **补充（2026-12-25 合并审查）**：同一请求体的 `clipSourcePlayurlBody` 也由对端说了算，`BilibiliClipMiner.buildPgcRequest` 从里面取出音轨地址原样交给 ffmpeg：填本机媒体路径会被裁成句子音频落卡，填内网地址会让主机去请求。只在交出前检查地址不够，ffmpeg 会自己重新解析域名、跟重定向，内容像播放列表时还会按里面的地址继续请求。
  修复：不是公网 http(s) 地址的直接拒；过了的也只给 ffmpeg 一条一次性的本机中继（`fushi/lib/src/mining/public_media_relay.dart`），由它按核对过的 IP 取字节，从头读时先认 ISO BMFF 开头，`Range` 原样转发（仍只取要裁的那一段）。
  测试：`fushi/test/mining/public_media_relay_test.dart`、`fushi/test/mining/bilibili_clip_miner_test.dart`、`fushi/test/mining/remote_mining_bilibili_branch_guard_test.dart`。
- **备注**：没有套用 BUG-2778 的 `bundledMediaOnly`：它连「主机用自己的词典补插图」（反馈 PDgaHL5qmj）需要的条目也剥掉。旧版客户端发来的局域网 http 音频地址主机不再替它下载，会换成主机自己音频源里的同一个词；两边都没有时卡照建、提示缺音频。
