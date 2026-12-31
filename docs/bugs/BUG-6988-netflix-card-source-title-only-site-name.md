## BUG-6988 · 网飞制卡的来源只有「Netflix」，没有剧名和集数
- **报告**：2026-12-31（反馈 w64VNcTngq：卡片来源只显示「Netflix 00:01:20 - 00:01:24」）
- **真实性**：✅ 真 bug（沿代码路径确认，未在真网飞页面复现）。标题只从页面取：`tools/browser-extension/subtitle-adapters.js` 的 `netflixDocumentTitle` 读标题栏 `[data-uia="video-title"]`，回落 `document.title`；标题栏随控制条收起就不在 DOM 里，而播放页的 `document.title` 常只有「Netflix」，去尾正则又要求前面有分隔符，于是原样返回站点名。`bridge-shim.js` 的立即出卡、`study-tracker.js`、`video-favorite.js`、`subtitle-panel.js` 各自直接用 `document.title`，同样只拿到「Netflix」。
- **[x] ① 已修复** — 主世界 `netflix-bridge.js` 从播放器 API（`getVideoMetadataByVideoId`）取剧名 / 季 / 集 / 分集名，发给隔离世界；`fushiPageTitle` 成为本页标题的唯一实现（元数据 → 标题栏 → 去掉站点名的页面标题），制卡、学习统计、视频收藏、手机遥控都走它。换集后只认与地址栏同一集的元数据。
- **[x] ② 已加自动化测试** — `tools/browser-extension/netflix-bridge.test.js`（元数据取值、变化才发、重放、退回 movieId）、`tools/browser-extension/subtitle-adapters.test.js`（标题优先级、换集、非网飞页）。
- **备注**：同一轮发现普通网页的纯文本卡丢掉页面标题：`buildRemoteMineResponse` 的纯文本分支只把例句交给落卡实现，标题与网址都没传；已改成把 `ImmersionMinePayload.textContext` 整份交过去（app 主机与 fushi_server 同一接口）。
