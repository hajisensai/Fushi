## BUG-5837 · 有声书制作台沿用已入库的章按任务内位置找，换了选章就一章也沿用不上
- **报告**：2026-12-04（多文件有声书 / 制作台审查，读代码发现）
- **真实性**：✅ 真 bug（沿代码路径确认，未在真机复现）。成品文件按「这次任务里排第几」命名：修复前 `fushi/lib/src/media/audiobook/tts/studio/tts_render_encode.dart:43-47`（`TtsRenderChapter.stem => ttsRenderFileStem(fileIndex)`，`tts_000`、`tts_001`…）；新任务沿用已入库的章时按同一个位置名去读持久目录（修复前 `tts_render_runner.dart:449-452` → `readTtsPersistedChapter(persistDir, chapter)`），而清单比对的是 spine 下标（`TtsChapterManifest.matches`，`tts_render_encode.dart:323`）。复现步骤：制作台只选第 2、3 章 → 开始（落成 `tts_000` = 第 2 章、`tts_001` = 第 3 章）；做完后全选 → 开始：第 1 章去读 `tts_000`（第 2 章的清单）、第 2 章读 `tts_001`（第 3 章的）、第 3 章读 `tts_002`（没有），全部对不上，整本重新编码；逐句缓存（512 MB 上限）被挤掉的句子还会重新请求在线声音，额度花两次。
- **根因**：章的身份用了「任务内位置」，而它只在一次任务里有意义；同一本书的成品跨任务应按章（spine 下标）认。
- **[x] ① 已修复（根因）** — 分支 `feat/tts-studio-chapter-merge`（提案 5a）：成品按章命名 `tts_sNNNN`（`ttsChapterFileStem`，补零让自然排序 = 字典序 = spine 顺序）；工作目录与持久目录里已编好的章一律按清单里的 `section` 认（`tts_chapter_set.dart` `readTtsStoredChapters` / `ttsStoredChaptersBySection` / `findTtsReusableChapter`），与文件名无关，旧版的 `tts_NNN` 成品照样能沿用，下一次入库时改成按章命名（`commitTtsChapterPlan`）。
- **[x] ② 已加自动化测试** — `fushi/test/media/audiobook/tts/studio/tts_chapter_set_test.dart`：`reuse follows the section, not the run position (bug 3)`（先做 {2,3} 再做全书 → 2、3 沿用；旧版按位置命名的库按章沿用并改名）。
- **备注**：同类：补回未配音句（BUG-5838）、「重新生成选中句」也拿任务记录当这本有声书的记录，一并改成按章清单派生。
