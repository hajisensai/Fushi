## BUG-7096 · 首页「今日」小统计按固定宽度分列，长时长被截断
- **报告**：2027-01-02（GitHub #6289，反馈 6W7XDQDiZJ）
- **真实性**：✅ 真 bug。修复前 `fushi/lib/src/pages/implementations/home_widget_rows.dart:324` 以固定 72 估列宽，:297 的单行数字超宽就显示省略号。240 × 60 的明细区分成三列，Roboto 下德语「12 Std. 34 Min.」需要 111.7，俄语「12 ч 34 мин.」需要 94.3。
- **[x] ① 已修复** — 按当前字体、语言和文字缩放量数字和说明。按实际宽高分列，空间不足时先省略零值，非零项分组翻页。极窄格里数字、说明各自缩放。周统计给合计留出空间，复习计数按实测行高排版。
- **[x] ② 已加自动化测试** — `home_widget_stat_grid_test.dart` 覆盖长时长、德俄标签、放大字号、翻页和尺寸变化，检查实际段落及绘制边界。`home_dashboard_page_test.dart` 和 `home_widgets_fill_test.dart` 覆盖今日排序、周统计及复习计数。
