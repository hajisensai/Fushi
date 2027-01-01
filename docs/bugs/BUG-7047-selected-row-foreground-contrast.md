## BUG-7047 · 选中行文字与底色撞色（视频章节、制作台步骤、快捷键侧栏、声音列表）
- **报告**：2027-01-01（用户转来的截图：播放器「章节」面板当前章的标题、时间、播放图标看不清）
- **真实性**：✅ 真 bug。`FushiListItem` 的 `pill` 选中底后来改成了主色实底（`fushi/lib/src/utils/components/fushi_list_item.dart` 的 `_buildGlassTile`），调用点仍按旧的 secondaryContainer 浅底给子件写死 `onSecondaryContainer`：`video_chapter_panel.dart` 的标题 / 时间 / 播放图标、`tts_studio_layout.dart` 的步骤图标、`shortcut_browser.part.dart` 的分类图标（Apple 下是主色压主色）/ 计数 / 改动点；`tts_voice_list_layout.dart` 行里的单选框与状态色也压在主色底上。
- **[x] ① 已修复** — 选中态的前景一律由行组件经 IconTheme / DefaultTextStyle 给，调用点不再写色；章节与声音列表是内容列表，改用柔和底 `tonalPill`。约束写进 `FushiListItemSelectedShape` 的注释。
- **[x] ② 已加自动化测试** — `fushi/test/widgets/selected_row_contrast_test.dart`：四处 × Fushi / Apple × 深 / 浅，选中行内每段文字与图标对底色的对比度 ≥ 3。
- **备注**：`anki_handlebar_picker.dart` 也用 `pill`，但在对话框里不铺底，不受影响。没有在真 app 里复测。
