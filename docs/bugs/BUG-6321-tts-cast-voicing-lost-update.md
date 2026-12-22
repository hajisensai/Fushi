## BUG-6321 · 小说有声书的选角表与未配音账本被并发任务互相覆盖
- **报告**：2026-12-22（#5376 审查报告里的编号 6253；修复取自 #5421）
- **真实性**：✅ 真 bug（沿代码路径确认，新增用例在旧代码上变红）。选角表 `TtsCastStore` 与账本 `CastVoicingStore` 只有整份 `save`，各任务都是「开头读一份快照 → 跑几分钟到几十分钟 → 整份写回」：`tts_unvoiced_backfill.dart` 补回、`tts_render_runner.dart` 渲染入库对账、`tts_cast_annotator.dart` AI 标注、`tts_studio_page.dart` 制作台编辑（含 `tts_cast_lines_page.dart`、`tts_cast_name_referents.dart`）。两件事同时进行，后写的把先写的声音、念法、种子或失败记录抹掉。
- **[x] ① 已修复** — 两个 store 加 `update(bookKey, mutate)`：按文件路径共用一把写锁，读最新 → 改 → 原子写；`save` 也过同一把锁。上面各处全部改成只提交自己那部分增量，`runTtsCastPasses` / `runTtsCastNameReferents` 不再接受「整份存盘」的回调。
  剩下仍用整份 `save` 的都是漫画卷的账本（生成 / 补回 / 换音频 / 撤销），读和写都在同一次 `mangaAudioWriteGate` 之内，不会读到旧快照。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/tts/tts_cast_test.dart`（两个 store 的并发 update）、`fushi/test/media/audiobook/tts/studio/tts_series_cast_backfill_test.dart`（补回与标注各自和并发写入交错）、`fushi/test/media/audiobook/tts/studio/tts_render_unvoiced_test.dart`（对账与补回交错）。
- **备注**：
