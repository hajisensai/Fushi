## BUG-6394 · lyrics-selection-favorite-without-position
- **报告**：2026-12-23（修 BUG-6411 时沿代码发现）
- **真实性**：✅ 已在 Chrome 加载生产文档复现。修前 `lyrics_mode_html.dart:1907` 只回传选中的行，独立歌词文档没有正文的 `normalizedOffset` / `normalizedLength`。`reader_fushi/chrome.part.dart:247,402` 提前取上次查词或后台正文的章号，`:4487,4543` 又直接读取空偏移，导致收藏缺位置、批注不可用。
- **[x] ① 已修复** — `c04522be2c`。按 BUG-6411 的行身份复核 cue，取首尾行两侧未选中的原文，剔除注音，按真实章文本校验后经 `ChapterTextMap` 换算学习单位。右键与触屏操作条共用同一份选区快照。跨章、旧载荷或无法可靠定位时仍可收藏文字，不写推测的位置，不提供批注。
- **[x] ② 已加自动化测试** — `fushi/test/reader/lyrics_selection_position_test.dart` 在 Chrome 验证原生和自绘选区、同一行的重复文字、注音、跨行、灰显行及窗口重排，另测异常端点、跨章与 SRT 唯一匹配。`reader_selection_controller_test.dart` 验证操作条原地刷新和查词状态变化后仍使用本次快照。
- **备注**：Windows 定向测试 18 个文件共 125 项通过。Chrome 两章样本验证第二处“鍵穴”落在第 2 章、偏移 6、长度 2。另用 Windows 离屏应用、单章自拟小说和静音音轨，在歌词 WebView2 建立自绘选区，通过操作条收藏并添加批注。截图确认只选中第二处“鍵穴”。应用内和退出后独立读库均确认收藏的 `(section_index, norm_char_offset, norm_char_length) = (0, 6, 2)`，批注的 `(section_index, char_offset) = (0, 6)`。桌面原生选区在 Chrome 验证，未操作实体鼠标和手机。
