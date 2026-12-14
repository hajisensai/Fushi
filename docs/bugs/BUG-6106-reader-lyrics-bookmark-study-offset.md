## BUG-6106 · 歌词模式书签及收藏回跳会播放前一句
- **报告**：2026-12-12（反馈 gjc8lx5v3X，HBK-AUDIT-230）
- **真实性**：✅ 真 bug。`fushi/lib/src/pages/implementations/reader_fushi/chrome.part.dart:4437–4446`（修前）把学习单位偏移和匹配文本 UTF-16 偏移直接比较。含英文和扩展汉字的段落中，两种偏移可指向不同的句子。
- **[x] ① 已修复** — 复用歌词进度跳转的映射和查找逻辑，逐句按 ChapterTextMap 换为学习区间。书签及收藏只取精确覆盖，普通字数跳转保留就近定位。
- **[x] ② 已加自动化测试** — `fushi/test/reader/lyrics_position_jump_test.dart` 检查 ABC 123𠮷猫だ 的两句区间、分界和超出末句的处理。
- **备注**：未上机验证实际播放。
