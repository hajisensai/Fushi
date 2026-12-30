## BUG-6503 · eq-fader-thumb-overlap
- **报告**：2026-12-25（用户：播放页「声音」侧栏里均衡器 10 个推子的圆钮挤在一起，「面板不够放」）
- **真实性**：✅ 真 bug，两处根因。
  1. `fushi_glass_toggles.dart` 的 `_appleSliderMetrics` 给固定圆钮尺寸（横向 24），从不看可用空间；侧栏里每段推子只有约 23 宽，圆钮必然互相盖住，按住放大 1.3 倍时更严重。
  2. 同一面板的低音 / 高音等读数停在半路不贴右：`_SliderTile` 的 Row 里 `Flexible` 与 `Spacer` 平分剩余空间，`Flexible` 没用完的那份留在行尾。同一写法全仓还有 14 处（同步对比分区头、游戏下载块、播放队列头、快捷键页两处、Apple Music 来源分组头、高级制卡对话框与布局编辑器的底栏、互联连接状态行、统计分区头、视频下载任务行、Apple 复习连续天数、浏览器站点徽章、导入来源徽章），尾部按钮不贴边、标题提前截断。
- **[x] ① 已修复** — 竖直的 `FushiSlider` 按列宽缩圆钮（按住放大后仍不出列，宽处尺寸不变），推子改用它，前级与各频段共用同一列宽；窄列里的读数缩放进一行。全部 `Flexible` + `Spacer` 一并改成 `Expanded` / `spaceBetween`（浏览页与漫画朗读条没有错位，也统一成 `Expanded`）。
- **[x] ② 已加自动化测试** — `fushi/test/pages/music_audio_effects_page_test.dart`（窄侧栏圆钮不重叠、一样大、读数贴右，Fushi / Apple 各一条）；`fushi/test/build/flexible_spacer_row_guard_test.dart`（语法树守卫，禁止再写这种行）。
- **备注**：墨水屏走 Material 20 px 圆钮，列内放得下，未改。
