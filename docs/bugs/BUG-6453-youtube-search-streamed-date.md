## BUG-6453 · YouTube 搜索结果里有直播回放时整次搜索失败
- **报告**：2026-12-24（录更新视频的歌词场景时发现：搜「lofi」抛 `FormatException: Invalid radix-10 number … Streamed`）
- **真实性**：✅ 真 bug。`packages/fushi_engine/lib/media/video/youtube_source_resolver.dart` 的 `searchYoutubeVideos` 用 youtube_explode_dart 2.5.3 的 `search`，它把发布时间文字解析成日期（`lib/src/extensions/helpers_extension.dart:170` `toDateTime`）。YouTube 网页把「Streamed 2 years ago」缩写成「Streamed 2y ago」后，按空格切成 3 段，`int.parse("Streamed")` 抛异常；一条直播回放就让整次搜索失败。影响音乐的 YouTube 音源搜索与 MV 在线匹配。上游 Hexer10/youtube_explode_dart #392 未修。
- **[x] ① 已修复** — 搜索改为直接请求 innertube `search` 的 JSON，由 `packages/fushi_engine/lib/media/video/youtube_search.dart` 只读候选要用的字段（不碰发布时间），读不懂的条目跳过；应答没有结果区才报错。真实网络复测「lofi」「YOASOBI アイドル」等 4 个词均正常。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/media/video/youtube_search_test.dart`
- **备注**：同时查过「碧天伴走 MyGO!!!!! Topic」返回 0 条：YouTube 接口本身就返回 0 条，不是解析漏掉。
