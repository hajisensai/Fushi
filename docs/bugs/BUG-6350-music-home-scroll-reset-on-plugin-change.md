## BUG-6350 · 音乐首页往下滚会弹回顶部：插件变更事件把整页换成加载态
- **报告**：2026-12-22（用户：「首页滚动会回弹」）
- **真实性**：✅ 真 bug（机制已用测试复现；用户机器上是哪一次事件触发未确认）。`fushi/lib/src/pages/implementations/music/music_library_page.dart` 订阅 `MusicPluginManager.changes` 的回调一律走 `_onLockSessionChanged`，而它在「会话未解锁」时把 `_snapshot` 置空。没用过上锁功能的用户恒为未解锁，于是插件装卸 / 启停、互联中继上下线、中继调用返回失败（`music_plugin_relay_client.dart` 每次失败都发一次）都会把整页换成加载圈，滚动视图卸载，数据回来后从顶部开始。由 `f3cd9104b8a`（来源上锁）引入。同一写法：`music_sources_page.dart` 收到同一事件把 `_rows` 置空。另有一处滚动几何问题：`SliverFushiCoverBlocks` 用 `SliverList`，总长按已建行的平均高推算，加大的首行进出缓存区时总长会变，滚动条拇指跟着跳。
- **[x] ① 已修复** — 只有「有来源新上了锁」才先清空再重读；其余变化保留旧内容，新数据到了原地替换；来源页同改（刚上锁的行立即拿掉）。`SliverFushiCoverBlocks` 改用 `SliverVariedExtentList`，行高与总长直接取自排布。
- **[x] ② 已加自动化测试** — `fushi/test/pages/music/music_home_scroll_stability_test.dart`（改回旧行为时变红）、`fushi/test/pages/music/music_sources_pages_test.dart`、`fushi/test/utils/components/sliver_fushi_cover_blocks_scroll_rebuild_test.dart`
- **备注**：未在用户的真实曲库上复测。
