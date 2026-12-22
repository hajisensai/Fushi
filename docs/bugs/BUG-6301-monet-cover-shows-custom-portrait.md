## BUG-6301 · 莫奈肖像选「封面」却显示之前导入的自定义图
- **报告**：2026-12-22（反馈 ZlmDvCTNKQ）
- **真实性**：✅ 真 bug。播放项的封面拆成两个字段：目录 / 在线封面在 `MusicPlayItem.coverPath`，只有内嵌封面的本地曲目 `coverPath` 为空、来源在 `embeddedCoverPath`（`fushi/lib/src/media/music/music_library_data.dart` `musicPlayItemOf`）。歌词动画宿主（`fushi/lib/src/pages/implementations/music/music_lyrics_page.dart` `_visualizerView`）只把 `item?.coverPath` 传进 `LyricVisualizerContext`，画面层收到 null 就当成没有封面，`monetPortraitPath` 于是回落到素材包里的自定义图，两个选项看起来一样。
- **[x] ① 已修复** — `LyricVisualizerContext` 改收整份封面来源 `MusicCoverSource`（`MusicPlayItem.coverSource`，内嵌封面与目录封面合成一份，两样都没有才是 null），样式里不再有单独的封面路径可传；来源 → 图片只剩 `lyricVisualizerCoverProvider` 一条规则，播放页、取色、流体背景都委托它。
- **[x] ② 已加自动化测试** — `fushi/test/media/music/visualizer/modes/monet_visualizer_test.dart`「只有内嵌封面时选「封面」用内嵌封面，不显示自定义图」、`fushi/test/media/music/visualizer/lyric_visualizer_host_test.dart`「只有内嵌封面 / 封面文件已不在」「背景图源：选封面时只有内嵌封面也用它」「制卡封面：只有内嵌封面时把图块写成文件」。
- **备注**：同类一并补齐：动画样式 monet / pendolo / tempera / cappella，动画背景 common / latent / monet / nomand，设置页的动画预览，歌词页制卡的封面图（内嵌封面写成临时文件交给卡片），卡拉 OK 画布，首页「继续听」速览。系统媒体卡（锁屏）、桌面小组件、iOS 实时活动与双屏伴屏只收文件路径，只有内嵌封面的歌在那里仍然没有图，本条没动。
