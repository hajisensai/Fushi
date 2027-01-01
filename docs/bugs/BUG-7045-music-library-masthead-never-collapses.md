## BUG-7045 · music-library-masthead-never-collapses
- **报告**：2027-01-01（用户：音乐的顶栏收不起来）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/music/music_library_page.dart` 的 `_chromeFloats` 只对「推荐」分区为真：首页 / 歌曲 / 专辑 / 艺人 / 歌单 / 来源 / 插件等分区整体排在大字页头下面，`_onChromeScroll` 直接丢掉它们的滚动，页头控制器收不到任何输入，所以永远不收。分区列表各写一份内边距、接不住页头让位，是当初只放行推荐页的原因。
- **[x] ① 已修复** — 删掉「浮 / 不浮」两套版面：所有分区都铺到页头底下、滚动都喂给页头控制器；各分区的滚动视图统一用 `musicBrowsePagePadding` 让位（删重复的 `appleMusicListPagePadding`）；空态也改成滚动视图，页头收起时曲库被清空能弹回来。
- **[x] ② 已加自动化测试** — `fushi/test/pages/music/music_home_scroll_stability_test.dart`：首页 / 歌曲 / 专辑 / 艺人往下滚收起、往回滚弹回，曲库被清空时弹回；`music_playlists_apple_layout_test.dart` 改为断言首行离页头一档间距。
- **备注**：未做实机复测。
