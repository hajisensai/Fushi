## BUG-6057 · subdl-tier-network-and-language-page
- **报告**：2026-12-14（用户：配置了 SubDL API，搜「Marvel's Agents of S.H.I.E.L.D.」搜不到）
- **真实性**：✅ 真 bug（两处）。用用户的 key 实测 SubDL API：IMDb tt2364582 / TMDB 1403 / 片名三档都命中该剧，但 `languages=JA` / `ZH` / `ZH_BG` 均 0 条（对照权力的游戏 JA 15 条，语言码无误）——日/中字幕站上本就没有。排查中确认的 app 侧缺陷：
  1. `SubdlClient.search` 逐档查询（IMDb → TMDB → 片名）时任一档抛错就整次失败，后面几档不再尝试；本机到 api.subdl.com TLS 握手频繁失败，`HandshakeException` 不被 `IOClient` 包装，又被 `ExternalProviderFailure.fromException` 归成 `unknown`「provider request failed」，看不出是网络。
  2. 搜索不带语言、只取第一页（SubDL 每页上限 30 条混全部语言），热门剧第一页常被其它语言占满，用户要的语言即使站上有也进不了候选，面板语言筛选里连 chip 都没有。
- **[x] ① 已修复** — `packages/fushi_engine/lib/media/video/subtitle/subdl_client.dart:385` 单档失败只记下、继续下一档（鉴权 / 额度 / 限流 / 付费墙仍立即报错），全部落空才报首个失败；`packages/fushi_engine/lib/media/external_provider.dart:70` 把 `SocketException` / `TlsException` / `HttpException` 归为 `network`（retryable）；`VideoSubtitleSearchRequest.preferredLanguages`（排序提示，非过滤）由字幕检索面板（`fushi/lib/src/pages/implementations/subtitle_search_panel.dart:1005`）与合集面板传入，SubDL 对首选语言另查一轮、按 url 去重后排在前面。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/subdl_client_test.dart`：单档网络失败降级到下一档、三档全网络失败报 `network`、首选语言另查合并去重、硬过滤下忽略首选语言。
- **备注**：`preferredLanguages` 目前只有 SubDL 消费；其它分页来源是否需要同样处理未评估。
