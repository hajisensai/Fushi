## BUG-5617 · SRS 复习页原生卡面在整条底栏上沿裁切，重播键那一行把释义挡成一大条空白
- **报告**：2026-11-29（用户：Android 竖屏 SRS 复习答案面截图，Fushi 卡片 + 底栏左侧重听键，红箭头从释义指向重听键右边的空白，原话「改一下不要挡住」）
- **真实性**：✅ 真 bug，`upstream/develop` 现状即有。根因 `fushi/lib/src/pages/implementations/srs/srs_review_page.dart:2868`（修前 `final double barCut = underBar ? _bottomBarHeight : 0;`）：BUG-4856 让原生卡面铺到底栏背后、在底栏上沿用 `_SrsBottomCutClipper` 裁掉，裁切高度取整条底栏高度，连最上面那行重播键（一颗 48dp 小键 + 下方间距，其余全空白）也算进去，卡面底部多出约 60dp 的空白带，释义在那里被截断。
- **[x] ① 已修复** — 重播行用 `_SrsHeightReporter` 回报自身高度（`_replayRowHeight`），裁切高度改为 `底栏高度 − 重播行高度`：裁切线落在「显示答案」/ 评分按钮块上沿（与无重播行时同样留 1.5 gap），重播键像浮动按钮压在卡面上（实心 tonal 键，平台视图上照常合成）。卡面底部滚动内边距仍是整条底栏高度，末尾内容能滚到重播键以上。重播键关闭 / 无卡时该行恒为 0 高（结构恒定，不残留旧高度）。
- **[x] ② 已加自动化测试** — `fushi/test/srs/srs_review_feedback_test.dart`「原生卡面裁切线不算重播行」：开重播键的 Fushi 卡片，裁切线在重播键下方、显示答案上方、底栏上沿以下，`SrsFushiCardView.bottomInset` 仍等于整条底栏高度；无重播行时裁切 = 底栏高度由 `srs_review_native_card_inset_test.dart` 守住。
- **备注**：真机肉眼复测待用户在下一版调试包上看。
- **后续**：2026-12-30 反馈 i9wAZdYMUT 拍板改回整条底栏上沿裁切：重播键压在卡面上，滚动途中会挡住它底下的释义。重播行现在是底栏的固定行，`_replayRowHeight` 已删；上面 ① ② 描述的是旧口径。
