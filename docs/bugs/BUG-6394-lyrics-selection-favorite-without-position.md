## BUG-6394 · lyrics-selection-favorite-without-position
- **报告**：2026-12-23（修 BUG-6393 时沿代码发现）
- **真实性**：✅ 真 bug（沿代码确认，未在 app 里复现）。歌词页划选后「收藏」/「批注」读的是 payload 的 `normalizedOffset` / `normalizedLength`（`reader_fushi/chrome.part.dart` `_toggleFavoriteSentence`），歌词文档给不出，收藏落库时没有章内位置；章号在解析选区之前取 `_lookupSectionIndex`，歌词页此时可能还是上一次查词的 cue 或正文当前章。
- **[ ] ① 未修复** — 方向：用 BUG-6393 的 `LyricsCueSelection` 换算精确到字的学习单位坐标与章号，不能直接拿整条 cue 的区间冒充选区。
- **[ ] ② 未加自动化测试** —
- **备注**：
