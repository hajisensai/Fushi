## BUG-6877 · 歌词动画八种样式不跟字体设置，落到系统默认字体
- **报告**：2026-12-25（用户问群唱气泡用的什么字体，随后要求把同类问题一块修；查出是没接字体设置）
- **真实性**：✅ 真 bug。群唱、diorama、fume、metaphor、monet、pendolo、sonnet、tempera 自己用 `TextPainter` 画字，不继承 `DefaultTextStyle`，又各自只读 `theme?.fontFamily`；没有 AI 主题时是 null，由引擎按系统回落（Windows 上日文落到 Yu Gothic UI）。例：修复前的 `cappella_visualizer.dart:425`、`tempera_scene.dart:808`。有声书里其余样式继承的是界面字体，与同一本书的正文、歌词页也不一致
- **[x] ① 已修复** — 字体收成一个入口 `LyricVisualizerContext.font`（主题字族在前，宿主字体 `hostFont` 接在后面），八种样式和副字幕都从这里取。音乐跟界面字体；有声书跟正文字体（`lyrics.part.dart` 的 `_lyricsVisualizerFont`，按书的内容语言回退）
- **[x] ② 已加自动化测试** — `fushi/test/media/music/visualizer/lyric_visualizer_shared_test.dart`（字体解析；守卫：样式目录不得直接读主题字族、画字就必须接字体）、`lyric_visualizer_settings_effect_test.dart`（宿主字体与正文字体传到群唱和继承型样式）
- **备注**：hanabi 的印章字、metaphor 的音符、monet 的图标字体是有意指定的，没动。没有在运行中的 app 里复测
