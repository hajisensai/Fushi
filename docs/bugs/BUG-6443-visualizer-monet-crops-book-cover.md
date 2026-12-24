## BUG-6443 · 歌词动画「莫奈」把竖版书封裁成正方形
- **报告**：2026-12-24（QQ 群：哈吉千歳，附图「右边支持一下长版书籍，让他别剪切」）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/music/lyrics/visualizer/modes/monet/monet_visualizer.dart` 的 `_portraitColumn` 把肖像框固定成正方形（长方形样式固定 0.74），图用 `BoxFit.cover` 填满，有声书的竖版封面上下被切掉。
- **[x] ① 已修复** — `monetPortraitFrameSize` 按图的真实宽高比开框：竖版、横版都不裁，专辑方封面保持原样；换图时框随交叉淡入变形。
- **[x] ② 已加自动化测试** — `monet_visualizer_test.dart`「肖像框照图的比例开」。
- **备注**：同类排查：墨染画整张图；时计的封面是圆表盘底纹、群唱的封面头像是九宫格切片，属设计，不改（群唱点头像可看整张封面）。
